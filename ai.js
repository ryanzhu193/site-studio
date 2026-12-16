// The AI side of Site Studio.
// Each AI company is a "provider" with the same two functions: run() and test().
// Only Anthropic (Claude) is built in today. To add another company later, add an
// entry to PROVIDERS with the same shape; nothing else in the app needs to change.

// Each company's official library is loaded only when it is used.
let Anthropic = null;
const loadAnthropic = async () => (Anthropic ||= (await import("./anthropic-sdk.js")).default);
let Gemini = null;
const loadGemini = async () => (Gemini ||= await import("./gemini-sdk.js"));

export class AIError extends Error {
  constructor(message, { retryable = false } = {}) {
    super(message);
    this.retryable = retryable;
  }
}

// Prices are US dollars per million tokens, used only for the "about $0.12" line.
const ANTHROPIC_MODELS = [
  { id: "claude-opus-5-5", label: "Claude Opus 5.5 (best, recommended)", price: { in: 4, out: 20, cacheRead: 0.2 }, fallbacks: true },
  { id: "claude-sonnet-5-5", label: "Claude Sonnet 5.5 (quicker, about half the cost)", price: { in: 2, out: 10, cacheRead: 0.1 }, fallbacks: true },
  { id: "claude-haiku-5-5", label: "Claude Haiku 5.5 (cheapest, small edits only)", price: { in: 0.1, out: 0.5, cacheRead: 0.01 }, fallbacks: false },
];

export const PROVIDERS = {
  gemini: {
    label: "Google Gemini (free)",
    keyPlaceholder: "AIza... or AQ....",
    keyHint: 'Free from <a href="https://aistudio.google.com/apikey" target="_blank" rel="noopener">Google AI Studio</a>, no card needed. On the free tier Google may read requests to improve its products, so don\'t type anything private.',
    models: [{ id: "auto", label: "Automatic (best free model)", price: { in: 0, out: 0, cacheRead: 0 } }],
    defaultModel: "auto",
    run: runGemini,
    test: testGemini,
    listModels: listGeminiModels,
  },
  anthropic: {
    label: "Anthropic (Claude, paid)",
    keyPlaceholder: "sk-ant-...",
    keyHint: 'From <a href="https://platform.claude.com/settings/keys" target="_blank" rel="noopener">platform.claude.com</a>. Pay-as-you-go, separate from a Claude subscription; roughly $0.10 to $0.40 per change.',
    models: ANTHROPIC_MODELS,
    defaultModel: "claude-opus-5-5",
    run: runAnthropic,
    test: testAnthropic,
  },
};

export function modelInfo(provider, modelId) {
  const p = PROVIDERS[provider];
  return p?.models.find((m) => m.id === modelId) || null;
}

export function estimateCost(provider, modelId, usage) {
  if (provider === "gemini") return 0; // Google's free tier
  const m = modelInfo(provider, modelId);
  const price = m?.price || { in: 4, out: 20, cacheRead: 0.2 };
  const u = usage || {};
  const dollars =
    (u.input_tokens || 0) * price.in +
    (u.cache_creation_input_tokens || 0) * price.in * 1.25 +
    (u.cache_read_input_tokens || 0) * price.cacheRead +
    (u.output_tokens || 0) * price.out;
  return dollars / 1e6;
}

function client(apiKey) {
  if (!Anthropic) throw new AIError("The AI library has not loaded yet.");
  // The key goes straight from this device to Anthropic. There is no server in between.
  return new Anthropic({ apiKey, dangerouslyAllowBrowser: true, maxRetries: 2 });
}

function explain(err) {
  if (err instanceof AIError) return err;
  if (!Anthropic) return new AIError(String(err?.message || err));
  if (err instanceof Anthropic.APIUserAbortError) return new AIError("Cancelled.");
  if (err instanceof Anthropic.AuthenticationError)
    return new AIError("The AI key was not accepted. Check it in Settings (it should start with sk-ant-).");
  if (err instanceof Anthropic.PermissionDeniedError)
    return new AIError("The AI key is not allowed to use this model. Try another model in Settings.");
  if (err instanceof Anthropic.NotFoundError)
    return new AIError("That AI model name was not found. Pick another model in Settings.");
  if (err instanceof Anthropic.RateLimitError)
    return new AIError("The AI service is busy or your account hit a limit. Wait a minute and try again.", { retryable: true });
  if (err instanceof Anthropic.BadRequestError) {
    const msg = String(err.message || "");
    if (/credit balance|billing|purchase credits/i.test(msg))
      return new AIError("Your Anthropic account is out of credit. Add credit at console.anthropic.com (Billing), then try again.");
    return new AIError("The AI could not take this request: " + msg.replace(/^\d+\s*/, ""));
  }
  if (err instanceof Anthropic.InternalServerError)
    return new AIError("The AI service had a hiccup. Please try again.", { retryable: true });
  if (err instanceof Anthropic.APIConnectionError)
    return new AIError("Could not reach the AI service. Check your internet connection and try again.", { retryable: true });
  return new AIError(String(err?.message || err));
}

/**
 * Ask Claude for a reply that matches `schema`.
 * onProgress({ chars, thinking }) is called while the reply streams in.
 * Returns { data, assistantMessage, usage, model }.
 */
async function runAnthropic({ apiKey, model, effort, system, messages: allMessages, schema, onProgress, signal }) {
  try { await loadAnthropic(); } catch { throw new AIError("Could not load the AI library. Check your internet connection."); }
  const messages = allMessages.map(({ role, content }) => ({ role, content }));
  const info = modelInfo("anthropic", model);
  const base = {
    model,
    max_tokens: 64000,
    system: [{ type: "text", text: system, cache_control: { type: "ephemeral" } }],
    messages,
    thinking: { type: "adaptive", display: "summarized" },
    output_config: { effort: effort || "high", format: { type: "json_schema", schema } },
  };
  // If the model declines a request, Anthropic quietly retries it on a suitable
  // fallback model instead of failing ("server-side fallback").
  const withFallback = info?.fallbacks
    ? { ...base, betas: ["server-side-fallback-2026-07-01"], fallbacks: "default" }
    : base;

  const attempt = async (params) => {
    let chars = 0;
    let thinking = "";
    const stream = client(apiKey).beta.messages.stream(params, { signal });
    stream.on("streamEvent", (ev) => {
      if (ev.type !== "content_block_delta") return;
      if (ev.delta.type === "text_delta") chars += ev.delta.text.length;
      else if (ev.delta.type === "thinking_delta") thinking += ev.delta.thinking;
      else return;
      onProgress?.({ chars, thinking });
    });
    return stream.finalMessage();
  };

  let msg;
  try {
    try {
      msg = await attempt(withFallback);
    } catch (err) {
      // An account or model that does not offer fallbacks: send the plain request.
      if (withFallback !== base && err instanceof Anthropic.BadRequestError && /fallback/i.test(String(err.message))) {
        msg = await attempt(base);
      } else throw err;
    }
  } catch (err) {
    throw explain(err);
  }

  if (msg.stop_reason === "refusal")
    throw new AIError("The AI declined this request. Try wording it differently.");
  if (msg.stop_reason === "max_tokens")
    throw new AIError("The AI's answer was too long and got cut off. Try asking for a smaller change.", { retryable: true });

  const text = msg.content.filter((b) => b.type === "text").map((b) => b.text).join("");
  let data;
  try {
    data = JSON.parse(text);
  } catch {
    throw new AIError("The AI's answer came back garbled. Please try again.", { retryable: true });
  }
  return { data, assistantMessage: { role: "assistant", content: msg.content }, usage: msg.usage, model: msg.model };
}

async function testAnthropic({ apiKey, model }) {
  try {
    await loadAnthropic();
    const m = await client(apiKey).models.retrieve(model);
    return `AI key works (${m.display_name || model}).`;
  } catch (err) {
    throw explain(err);
  }
}

// ---------------- Google Gemini (free tier) ----------------

const GEMINI_SKIP = /image|tts|audio|live|embed|vision|aqa|learnlm|robotics|computer|native|exp|gemma|nano|veo|imagen/i;

function versionOf(id) {
  const m = id.match(/gemini-(\d+)(?:\.(\d+))?/);
  return m ? Number(m[1]) * 100 + Number(m[2] || 0) : 0;
}

// Best first: newest "Flash" (fast, free), then "Pro", then "Flash-Lite"; previews after finished models.
function rankGemini(ids) {
  const score = (id) => {
    let s = versionOf(id) * 10;
    if (/flash-lite/.test(id)) s -= 3;
    else if (/flash/.test(id)) s += 2;
    if (/preview/.test(id)) s -= 5;
    if (/pro|argon|carbon|ultra/.test(id)) s -= 100000; // paid-only on Google's free tier
    if (/latest/.test(id)) s -= 1;
    return s;
  };
  return [...ids].sort((a, b) => score(b) - score(a));
}

async function geminiClient(apiKey) {
  try {
    const { GoogleGenAI } = await loadGemini();
    return new GoogleGenAI({ apiKey });
  } catch {
    throw new AIError("Could not load the AI library. Check your internet connection.");
  }
}

function explainGemini(err) {
  if (err instanceof AIError) return err;
  if (err?.name === "AbortError" || /abort/i.test(String(err?.message))) return new AIError("Cancelled.");
  const status = err?.status;
  const msg = String(err?.message || err);
  if (status === 400 && /api key/i.test(msg)) return new AIError("The Google AI key was not accepted. Check it in Settings (it starts with AIza or AQ.).");
  if (status === 401 || status === 403) return new AIError("The Google AI key was not accepted, or it isn't allowed to use this model. Check it in Settings.");
  if (status === 404) return new AIError("That Google AI model wasn't found. Choose Automatic in Settings.", { retryable: true });
  if (status === 429) return new AIError("You've reached Google's free limit for now. Wait a minute and try again. If it keeps happening, the daily limit is used up; it resets each day.", { retryable: true });
  if (status >= 500) return new AIError("Google's AI service had a hiccup. Please try again.", { retryable: true });
  if (/fetch|network|load failed/i.test(msg)) return new AIError("Could not reach Google's AI service. Check your internet connection and try again.", { retryable: true });
  return new AIError("Google's AI said: " + msg.slice(0, 300));
}

async function listGeminiModels({ apiKey }) {
  const ai = await geminiClient(apiKey);
  const ids = [];
  try {
    const pager = await ai.models.list({ config: { pageSize: 100 } });
    for await (const m of pager) {
      const id = String(m.name || "").replace(/^models\//, "");
      const actions = m.supportedActions || [];
      if (!/^gemini-/.test(id) || GEMINI_SKIP.test(id)) continue;
      if (actions.length && !actions.includes("generateContent")) continue;
      ids.push(id);
    }
  } catch (err) {
    throw explainGemini(err);
  }
  return rankGemini(ids);
}

// Turn the app's conversation into Gemini's format.
function toGeminiContents(messages) {
  return messages.map((m) => {
    if (m.role === "assistant" && m.geminiParts) return { role: "model", parts: m.geminiParts };
    const parts = [];
    for (const b of m.content) {
      if (b.type === "text") parts.push({ text: b.text });
      else if (b.type === "image") parts.push({ inlineData: { mimeType: b.source.media_type, data: b.source.data } });
    }
    return { role: m.role === "assistant" ? "model" : "user", parts };
  });
}

const EFFORT_TO_LEVEL = { medium: "MEDIUM", high: "HIGH", xhigh: "HIGH" };

async function runGemini({ apiKey, model, effort, system, messages, schema, onProgress, signal, modelChoices }) {
  const ai = await geminiClient(apiKey);
  const contents = toGeminiContents(messages);
  const candidates = model === "auto" ? (modelChoices?.length ? modelChoices.slice(0, 4) : await listGeminiModels({ apiKey }).then((l) => l.slice(0, 4))) : [model];
  if (!candidates.length) throw new AIError("Your Google AI key can't use any suitable model. Check it in Settings.");

  const attempt = async (id, config) => {
    let text = "";
    let thinking = "";
    const parts = [];
    let finish = "";
    let usage = null;
    const stream = await ai.models.generateContentStream({ model: id, contents, config: { ...config, abortSignal: signal } });
    for await (const chunk of stream) {
      const c = chunk.candidates?.[0];
      if (c?.finishReason) finish = c.finishReason;
      if (chunk.usageMetadata) usage = chunk.usageMetadata;
      for (const p of c?.content?.parts || []) {
        parts.push(p);
        if (p.thought) thinking += p.text || "";
        else if (p.text) text += p.text;
      }
      onProgress?.({ chars: text.length, thinking });
    }
    return { text, parts, finish, usage, id };
  };

  const full = {
    systemInstruction: system,
    responseMimeType: "application/json",
    responseJsonSchema: schema,
    maxOutputTokens: 65536,
    thinkingConfig: { includeThoughts: true, thinkingLevel: EFFORT_TO_LEVEL[effort] || "HIGH" },
  };
  // Simpler set-ups to fall back on if a model doesn't accept every option.
  const configs = [
    full,
    { ...full, thinkingConfig: { includeThoughts: true } },
    { systemInstruction: system + "\n\nReply with only the JSON object, matching this JSON Schema:\n" + JSON.stringify(schema), responseMimeType: "application/json", maxOutputTokens: 65536 },
  ];

  let res = null;
  let lastErr = null;
  outer: for (const id of candidates) {
    for (const config of configs) {
      try {
        res = await attempt(id, config);
        break outer;
      } catch (err) {
        lastErr = err;
        if (signal?.aborted) throw explainGemini(err);
        if (err?.status === 400 && !/api key/i.test(String(err.message))) continue; // try a simpler set-up
        if (err?.status === 429 || err?.status === 404 || (err?.status >= 500 && candidates.length > 1)) continue outer; // try the next model
        throw explainGemini(err);
      }
    }
  }
  if (!res) throw explainGemini(lastErr);
  if (res.finish === "MAX_TOKENS") throw new AIError("The AI's answer was too long and got cut off. Try asking for a smaller change.", { retryable: true });
  if (/SAFETY|PROHIBITED|BLOCKLIST|RECITATION/.test(res.finish)) throw new AIError("The AI declined this request. Try wording it differently.");
  let data;
  try {
    data = JSON.parse(res.text.trim().replace(/^```(?:json)?\s*|\s*```$/g, ""));
  } catch {
    throw new AIError("The AI's answer came back garbled. Please try again.", { retryable: true });
  }
  return {
    data,
    assistantMessage: { role: "assistant", content: [{ type: "text", text: res.text }], geminiParts: res.parts },
    usage: res.usage,
    model: res.id,
  };
}

async function testGemini({ apiKey, model }) {
  const list = await listGeminiModels({ apiKey });
  if (!list.length) throw new AIError("The Google AI key works, but no suitable model is available to it.");
  const using = model === "auto" ? list[0] : model;
  return `Google AI key works (using ${using}).`;
}
