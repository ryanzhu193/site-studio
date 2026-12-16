// Site Studio: describe a change, see options and a preview, then publish.

import { PROVIDERS, estimateCost, AIError } from "./ai.js";
import { GitHub, GitHubError, bytesToB64 } from "./github.js";
import { RESPONSE_SCHEMA, buildSystem, buildSiteBlock, buildRequestText } from "./prompt.js";
import { applyOption, buildPreview, pagesFor, renderDiff } from "./edits.js";

const APP_VERSION = "1.2";
const $ = (s) => document.querySelector(s);
const $$ = (s) => [...document.querySelectorAll(s)];
const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

// ---------- Settings (kept on this device only) ----------

const SETTINGS_KEY = "siteStudio.settings";
const DEFAULTS = { provider: "gemini", apiKey: "", keys: {}, model: "auto", geminiModels: [], customModel: "", effort: "high", ghToken: "", repo: "ryanzhu193/ryanzhupiano-site" };

function loadSettings() {
  try {
    return { ...DEFAULTS, ...JSON.parse(localStorage.getItem(SETTINGS_KEY) || "{}") };
  } catch {
    return { ...DEFAULTS };
  }
}
let settings = loadSettings();
const ready = () => settings.apiKey && settings.ghToken && settings.repo;
const modelId = () => (settings.model === "custom" ? settings.customModel.trim() : settings.model);
const github = () => new GitHub(settings.ghToken, settings.repo);

// ---------- Screens ----------

const TAB_OF = { welcome: "new", compose: "new", working: "new", result: "new", preview: "new", publish: "new", pending: "pending", settings: "settings" };
let current = "compose";

function show(view) {
  current = view;
  $$(".view").forEach((v) => (v.hidden = v.id !== "view-" + view));
  const tab = TAB_OF[view];
  $$(".tabs button").forEach((b) => (b.dataset.tab === tab ? b.setAttribute("aria-current", "page") : b.removeAttribute("aria-current")));
  window.scrollTo(0, 0);
}

let toastTimer;
function toast(text, bad = false) {
  const t = $("#toast");
  t.textContent = text;
  t.classList.toggle("bad", bad);
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => (t.hidden = true), bad ? 9000 : 2500);
}

// The "New change" tab returns to whatever step the current change is at.
let newTabView = "compose";
function goTab(tab) {
  if (tab === "new") show(ready() ? newTabView : "welcome");
  else if (tab === "pending") { show("pending"); refreshPending(); }
  else { fillSettings(); show("settings"); }
}

// ---------- The conversation with the AI ----------

const state = {
  request: "",
  attachments: [], // { name, kind, mime, base64, width, height, thumb, visionB64 }
  site: null,
  messages: [],
  system: "",
  result: null, // last AI reply
  applied: [], // per option: { files, changes, errors }
  cost: 0,
  abort: null,
};

function resetConversation() {
  Object.assign(state, { modelUsed: null, request: "", attachments: [], site: null, messages: [], system: "", result: null, applied: [], cost: 0, abort: null });
  $("#request").value = "";
  $("#reply").value = "";
  renderAttachments();
  newTabView = "compose";
}

function working(title, status) {
  $("#working-title").textContent = title;
  $("#working-status").textContent = status;
  $("#working-thought").textContent = "";
  show("working");
}

async function startRequest(text) {
  state.request = text;
  state.abort = new AbortController();
  newTabView = "working";
  working("Reading your site", "Fetching the latest files from GitHub.");
  try {
    state.site = await github().loadSite({
      signal: state.abort.signal,
      onProgress: (n, total) => ($("#working-status").textContent = `Reading files (${n} of ${total}).`),
    });
    // Never overwrite an existing site file by accident: give a clashing attachment a new name.
    for (const a of state.attachments) {
      const [base, ext] = [a.name.replace(/\.[^.]+$/, ""), (a.name.match(/\.[^.]+$/) || [""])[0]];
      for (let n = 2; state.site.allPaths.has(a.name); n++) a.name = `${base}-${n}${ext}`;
    }
    state.system = buildSystem(state.site.text["CLAUDE.md"]);
    const content = [{ type: "text", text: buildSiteBlock(state.site), cache_control: { type: "ephemeral" } }];
    for (const a of state.attachments) if (a.visionB64) content.push({ type: "image", source: { type: "base64", media_type: "image/jpeg", data: a.visionB64 } });
    content.push({ type: "text", text: buildRequestText(text, state.attachments, state.site.allPaths) });
    state.messages = [{ role: "user", content }];
    await askAI();
  } catch (err) {
    fail(err);
  }
}

async function sendReply(text) {
  state.messages.push({ role: "user", content: [{ type: "text", text }] });
  state.abort = new AbortController();
  newTabView = "working";
  try {
    await askAI();
  } catch (err) {
    state.messages.pop();
    fail(err);
  }
}

async function callModel(title) {
  working(title, "Thinking about your request.");
  const provider = PROVIDERS[settings.provider] || PROVIDERS.anthropic;
  const started = Date.now();
  const tick = setInterval(() => {
    const s = Math.round((Date.now() - started) / 1000);
    const el = $("#working-status");
    if (el.dataset.chars) el.textContent = `Writing the changes (${Number(el.dataset.chars).toLocaleString()} characters, ${s} s).`;
    else el.textContent = `Thinking about your request (${s} s).`;
  }, 1000);
  $("#working-status").dataset.chars = "";
  try {
    const res = await provider.run({
      apiKey: settings.apiKey,
      model: modelId(),
      effort: settings.effort,
      system: state.system,
      messages: state.messages,
      schema: RESPONSE_SCHEMA,
      signal: state.abort.signal,
      // Stay with the model that already answered in this conversation.
      modelChoices: state.modelUsed ? [state.modelUsed, ...(settings.geminiModels || []).filter((m) => m !== state.modelUsed)] : settings.geminiModels,
      onProgress: ({ chars, thinking }) => {
        if (chars) $("#working-status").dataset.chars = chars;
        if (thinking) $("#working-thought").textContent = thinking.slice(-400);
      },
    });
    state.cost += estimateCost(settings.provider, modelId(), res.usage);
    state.modelUsed = res.model;
    state.messages.push(res.assistantMessage);
    return res.data;
  } finally {
    clearInterval(tick);
  }
}

async function askAI() {
  let data = await callModel("Working on it");
  let applied = applyAll(data);
  // If an edit doesn't fit the files exactly, give the AI one chance to correct it.
  const problems = applied.flatMap((a, i) => a.errors.map((e) => `Option ${i + 1}: ${e}`));
  if (data.kind === "proposal" && problems.length) {
    state.messages.push({
      role: "user",
      content: [{ type: "text", text: `(Message from the app, not from Ryan.) Some edits could not be applied:\n${problems.join("\n")}\nSend your whole reply again with these corrected. Copy each "find" text exactly from the files as they were at the start.` }],
    });
    data = await callModel("Fixing a small problem");
    applied = applyAll(data);
  }
  state.result = data;
  state.applied = applied;
  renderResult();
}

function applyAll(data) {
  if (data.kind !== "proposal") return [];
  return (data.options || []).map((o) => applyOption(state.site, o, state.attachments));
}

function fail(err) {
  const cancelled = /cancel/i.test(err?.message || "");
  if (!(err instanceof AIError || err instanceof GitHubError)) console.error(err);
  if (state.result) {
    newTabView = "result";
    renderResult();
  } else {
    newTabView = "compose";
    show("compose");
  }
  if (!cancelled) toast(err?.message || String(err), true);
}

// ---------- Showing the AI's reply ----------

function renderResult() {
  const d = state.result;
  newTabView = "result";
  $("#you-asked").textContent = state.request;
  $("#result-message").textContent = d.message || "";
  const isQ = d.kind === "question";
  $("#question-box").hidden = !isQ;
  $("#question-text").textContent = d.question || "";
  const choices = $("#choices");
  choices.innerHTML = "";
  if (isQ) {
    for (const c of d.choices || []) {
      const b = document.createElement("button");
      b.type = "button";
      b.className = "btn ghost";
      b.textContent = c;
      b.onclick = () => sendReply(c);
      choices.append(b);
    }
  }
  const box = $("#options");
  box.innerHTML = "";
  (d.kind === "proposal" ? d.options : []).forEach((o, i) => {
    const a = state.applied[i];
    const n = Object.keys(a.changes).length;
    const card = document.createElement("div");
    card.className = "card";
    const label = d.options.length > 1 ? `Option ${i + 1}: ` : "";
    card.innerHTML = `<h2>${esc(label + o.title)}</h2><p>${esc(o.summary)}</p>
      <p class="files">${n ? `Changes ${n} file${n > 1 ? "s" : ""}: ${esc(Object.keys(a.changes).join(", "))}` : "No changes to the files."}</p>
      ${a.errors.length ? `<p class="err">This option has a problem and can't be used. Ask again below, or try another option.</p>` : ""}
      <div class="row"><button type="button" class="btn small" ${a.errors.length || !n ? "disabled" : ""}>Preview</button></div>`;
    card.querySelector("button").onclick = () => openPreview(i);
    box.append(card);
  });
  $("#reply-label").textContent = isQ ? "Or type your own answer" : d.kind === "answer" ? "Ask something else, or describe a change" : "Anything to add or change?";
  $("#reply").value = "";
  $("#cost-line").textContent = settings.provider === "gemini" ? "Free (Google's free tier)." : state.cost ? `This request has cost about $${state.cost < 0.01 ? "0.01" : state.cost.toFixed(2)} so far.` : "";
  show("result");
}

// ---------- Preview ----------

let pv = { index: 0, page: "index.html", mode: "after" };

function openPreview(i) {
  const o = state.result.options[i];
  const applied = state.applied[i];
  const { primary, all } = pagesFor(state.site, applied);
  pv = { index: i, page: primary[0] || all[0] || "index.html", mode: "after" };
  $("#preview-title").textContent = o.title;
  $("#preview-summary").textContent = o.summary;
  const sel = $("#preview-page");
  sel.innerHTML = all.map((f) => `<option value="${esc(f)}">${esc(pageName(f))}${primary.includes(f) ? " (changed)" : ""}</option>`).join("");
  sel.value = pv.page;
  newTabView = "preview";
  show("preview");
  renderPreview();
}

function pageName(f) {
  if (f === "index.html") return "Home";
  return f.replace(/\.html?$/i, "").replace(/[-_]/g, " ").replace(/\b\w/g, (c) => c.toUpperCase());
}

function renderPreview() {
  const applied = state.applied[pv.index];
  $$(".seg button").forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.show === pv.mode)));
  const diff = pv.mode === "changes";
  $(".frame-box").hidden = diff;
  $("#diff-box").hidden = !diff;
  $("#preview-page").disabled = diff;
  if (diff) {
    $("#diff-box").innerHTML = renderDiff(state.site, applied);
    return;
  }
  const files = pv.mode === "after" ? applied.files : state.site.text;
  const atts = pv.mode === "after" ? state.attachments : [];
  $("#preview-frame").srcdoc = buildPreview(pv.page, files, atts, state.site.rawBase, pv.mode === "after" ? state.site.text[pv.page] : undefined);
}

window.addEventListener("message", (e) => {
  const p = e.data?.studioNav;
  if (!p || current !== "preview") return;
  const sel = $("#preview-page");
  if (![...sel.options].some((o) => o.value === p)) return;
  sel.value = pv.page = p;
  renderPreview();
});

// ---------- Saving and publishing ----------

let lastPR = null;

function branchName(title) {
  const d = new Date();
  const stamp = `${d.getFullYear()}${String(d.getMonth() + 1).padStart(2, "0")}${String(d.getDate()).padStart(2, "0")}-${String(d.getHours()).padStart(2, "0")}${String(d.getMinutes()).padStart(2, "0")}${String(d.getSeconds()).padStart(2, "0")}`;
  const slug = title.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "").slice(0, 40) || "change";
  return `studio/${stamp}-${slug}`;
}

async function approve() {
  const o = state.result.options[pv.index];
  const applied = state.applied[pv.index];
  if (applied.errors.length) return;
  newTabView = "publish";
  show("publish");
  $("#publish-title").textContent = "Saving your change";
  $("#publish-spinner").hidden = false;
  $("#publish-done").hidden = true;
  $("#publish-status").textContent = "Starting.";
  const changes = {};
  for (const [p, c] of Object.entries(applied.changes)) changes[p] = c.deleted ? { deleted: true } : c.base64 ? { base64: c.base64 } : { text: c.text };
  const body = `**Requested in Site Studio:**\n\n> ${state.request.replace(/\n/g, "\n> ")}\n\n**What changes:** ${o.summary}\n\nFiles: ${Object.keys(changes).join(", ")}\n\n_Made with Site Studio (${state.modelUsed || modelId()})._`;
  try {
    lastPR = await github().propose({
      baseSha: state.site.sha,
      baseBranch: state.site.branch,
      changes,
      branchName: branchName(o.title),
      title: o.title,
      body,
      onStatus: (s) => ($("#publish-status").textContent = s + "."),
    });
    $("#publish-title").textContent = "Your change is ready";
    $("#publish-spinner").hidden = true;
    $("#publish-status").textContent = "";
    $("#publish-text").textContent = "It's saved as a proposed change. Your website won't change until you publish it.";
    $("#pr-link").href = lastPR.html_url;
    $("#merge-btn").hidden = false;
    $("#merge-btn").disabled = false;
    $("#publish-done").hidden = false;
    updatePendingCount();
  } catch (err) {
    newTabView = "preview";
    show("preview");
    toast(err.message, true);
  }
}

async function publishPR(pr, button) {
  if (button) button.disabled = true;
  try {
    await github().publish(pr);
    return true;
  } catch (err) {
    toast(err.message, true);
    if (button) button.disabled = false;
    return false;
  }
}

async function mergeLast() {
  $("#merge-btn").disabled = true;
  $("#publish-status").textContent = "Publishing.";
  if (await publishPR(lastPR)) {
    $("#publish-title").textContent = "Published";
    $("#publish-status").textContent = "";
    $("#publish-text").innerHTML = `Your website will show the change in about two minutes. <a href="${esc(state.site.liveUrl)}" target="_blank" rel="noopener">Open my website</a>`;
    $("#merge-btn").hidden = true;
    updatePendingCount();
  } else {
    $("#publish-status").textContent = "";
  }
}

// ---------- Waiting list ----------

async function refreshPending() {
  const list = $("#pending-list");
  if (!ready()) {
    list.innerHTML = `<p class="hint">Add your keys in Settings first.</p>`;
    return;
  }
  list.innerHTML = `<p class="hint">Loading.</p>`;
  try {
    const prs = await github().listOpen();
    setCount(prs.length);
    if (!prs.length) {
      list.innerHTML = `<p>Nothing is waiting. Everything you approved is on your website.</p>`;
      return;
    }
    list.innerHTML = "";
    for (const pr of prs) {
      const card = document.createElement("div");
      card.className = "card";
      const when = new Date(pr.created_at).toLocaleString(undefined, { day: "numeric", month: "short", hour: "numeric", minute: "2-digit" });
      card.innerHTML = `<h2>${esc(pr.title)}</h2><p class="meta">Saved ${esc(when)}</p>
        <div class="row"><button type="button" class="btn small" data-a="publish">Publish</button>
        <a class="btn ghost small" href="${esc(pr.html_url)}" target="_blank" rel="noopener">See on GitHub</a>
        <button type="button" class="btn danger small" data-a="discard">Discard</button></div>`;
      card.querySelector('[data-a="publish"]').onclick = async (e) => {
        if (await publishPR(pr, e.currentTarget)) {
          toast("Published. Your website will update in about two minutes.");
          refreshPending();
        }
      };
      card.querySelector('[data-a="discard"]').onclick = async (e) => {
        const b = e.currentTarget;
        if (b.dataset.sure !== "1") {
          b.dataset.sure = "1";
          b.textContent = "Tap again to discard";
          return;
        }
        b.disabled = true;
        try {
          await github().discard(pr);
          toast("Discarded. Your website is unchanged.");
          refreshPending();
        } catch (err) {
          toast(err.message, true);
          b.disabled = false;
        }
      };
      list.append(card);
    }
  } catch (err) {
    list.innerHTML = `<p class="bad-text">${esc(err.message)}</p>`;
  }
}

function setCount(n) {
  const c = $("#pending-count");
  c.textContent = n;
  c.hidden = !n;
}

async function updatePendingCount() {
  if (!ready()) return;
  try {
    setCount((await github().listOpen()).length);
  } catch {
    /* not important */
  }
}

// ---------- Attachments ----------

function cleanName(name, forceExt) {
  let [base, ext] = [name.replace(/\.[^.]+$/, ""), (name.match(/\.([^.]+)$/) || [, ""])[1].toLowerCase()];
  if (forceExt) ext = forceExt;
  base = base.normalize("NFKD").replace(/[̀-ͯ]/g, "").replace(/[^A-Za-z0-9]+/g, "-").replace(/^-|-$/g, "") || "file";
  return ext ? `${base}.${ext}` : base;
}

function loadImage(file) {
  return new Promise((res, rej) => {
    const url = URL.createObjectURL(file);
    const img = new Image();
    img.onload = () => res({ img, url });
    img.onerror = () => rej(new Error("Could not read that photo."));
    img.src = url;
  });
}

function canvasB64(img, maxSide, quality) {
  const scale = Math.min(1, maxSide / Math.max(img.naturalWidth, img.naturalHeight));
  const c = document.createElement("canvas");
  c.width = Math.round(img.naturalWidth * scale);
  c.height = Math.round(img.naturalHeight * scale);
  c.getContext("2d").drawImage(img, 0, 0, c.width, c.height);
  return { b64: c.toDataURL("image/jpeg", quality).split(",")[1], width: c.width, height: c.height };
}

async function addFiles(fileList) {
  for (const file of fileList) {
    try {
      if (file.type.startsWith("image/") && !/svg|gif/.test(file.type)) {
        // Photos are resized to at most 2400 pixels so the website stays fast.
        const { img, url } = await loadImage(file);
        const big = canvasB64(img, 2400, 0.86);
        const small = canvasB64(img, 1200, 0.8);
        state.attachments.push({ name: cleanName(file.name, "jpg"), kind: "photo", mime: "image/jpeg", base64: big.b64, width: big.width, height: big.height, thumb: url, visionB64: small.b64 });
      } else {
        if (file.size > 20 * 1024 * 1024) throw new Error(`${file.name} is larger than 20 MB.`);
        const bytes = new Uint8Array(await file.arrayBuffer());
        const kind = /pdf/.test(file.type) ? "PDF" : file.type || "file";
        state.attachments.push({ name: cleanName(file.name), kind, mime: file.type || "application/octet-stream", base64: bytesToB64(bytes) });
      }
    } catch (err) {
      toast(err.message, true);
    }
  }
  renderAttachments();
}

function renderAttachments() {
  const ul = $("#attach-list");
  ul.innerHTML = "";
  state.attachments.forEach((a, i) => {
    const li = document.createElement("li");
    li.innerHTML = `${a.thumb ? `<img src="${a.thumb}" alt="">` : ""}<span>${esc(a.name)}</span><button type="button" aria-label="Remove ${esc(a.name)}">×</button>`;
    li.querySelector("button").onclick = () => {
      state.attachments.splice(i, 1);
      renderAttachments();
    };
    ul.append(li);
  });
}

// ---------- Settings screen ----------

let shownProvider = null;
function fillSettings() {
  const pSel = $("#set-provider");
  pSel.innerHTML = Object.entries(PROVIDERS).map(([id, p]) => `<option value="${id}">${esc(p.label)}</option>`).join("");
  pSel.value = settings.provider;
  shownProvider = settings.provider;
  fillModels();
  $("#set-api-key").value = settings.apiKey;
  $("#set-model-custom").value = settings.customModel;
  $("#set-effort").value = settings.effort;
  $("#set-gh-token").value = settings.ghToken;
  $("#set-repo").value = settings.repo;
  $("#settings-status").textContent = "";
}

// Each AI company has its own key; switching company shows that company's key.
function switchProvider() {
  const keys = (settings.keys ||= {});
  if (shownProvider) keys[shownProvider] = $("#set-api-key").value.trim();
  shownProvider = $("#set-provider").value;
  $("#set-api-key").value = keys[shownProvider] || "";
  fillModels();
}

function fillModels() {
  const p = PROVIDERS[$("#set-provider").value] || PROVIDERS.gemini;
  $("#set-api-key").placeholder = p.keyPlaceholder;
  $("#key-hint").innerHTML = p.keyHint || "";
  const sel = $("#set-model");
  const extra = $("#set-provider").value === "gemini" ? (settings.geminiModels || []).map((id) => ({ id, label: id })) : [];
  const models = [...p.models, ...extra];
  sel.innerHTML = models.map((m) => `<option value="${esc(m.id)}">${esc(m.label)}</option>`).join("") + `<option value="custom">Other (type a model name)</option>`;
  sel.value = models.some((m) => m.id === settings.model) || settings.model === "custom" ? settings.model : p.defaultModel;
  toggleCustom();
}

function toggleCustom() {
  const custom = $("#set-model").value === "custom";
  $("#set-model-custom").hidden = !custom;
  $("#set-model-custom-label").hidden = !custom;
}

function readSettingsForm() {
  const keys = { ...(settings.keys || {}), [$("#set-provider").value]: $("#set-api-key").value.trim() };
  return {
    keys,
    provider: $("#set-provider").value,
    apiKey: $("#set-api-key").value.trim(),
    model: $("#set-model").value,
    customModel: $("#set-model-custom").value.trim(),
    effort: $("#set-effort").value,
    ghToken: $("#set-gh-token").value.trim(),
    repo: $("#set-repo").value.trim() || DEFAULTS.repo,
    geminiModels: settings.geminiModels || [],
  };
}

function saveSettings() {
  settings = readSettingsForm();
  localStorage.setItem(SETTINGS_KEY, JSON.stringify(settings));
}

async function testKeys() {
  saveSettings();
  const status = $("#settings-status");
  status.textContent = "Testing.";
  const lines = [];
  try {
    const p = PROVIDERS[settings.provider];
    if (p.listModels) {
      settings.geminiModels = await p.listModels({ apiKey: settings.apiKey });
      localStorage.setItem(SETTINGS_KEY, JSON.stringify(settings));
      fillModels();
    }
    lines.push("✓ " + (await p.test({ apiKey: settings.apiKey, model: modelId() })));
  } catch (err) {
    lines.push("✗ " + err.message);
  }
  try {
    lines.push("✓ " + (await github().test()));
  } catch (err) {
    lines.push("✗ " + err.message);
  }
  status.innerHTML = lines.map((l) => `<span class="${l.startsWith("✓") ? "good" : "bad-text"}">${esc(l)}</span>`).join("<br>");
}

// ---------- Wiring ----------

function init() {
  $("#app-version").textContent = APP_VERSION;
  $$(".tabs button").forEach((b) => (b.onclick = () => goTab(b.dataset.tab)));
  $$("[data-goto]").forEach((b) => (b.onclick = () => goTab(b.dataset.goto)));
  $$('[data-action="start-over"]').forEach((b) => (b.onclick = () => { resetConversation(); show("compose"); }));

  $("#compose-form").onsubmit = (e) => {
    e.preventDefault();
    const text = $("#request").value.trim();
    if (!text) return toast("Type what you'd like to change first.");
    startRequest(text);
  };
  $("#files").onchange = (e) => {
    addFiles([...e.target.files]);
    e.target.value = "";
  };
  $$(".examples .link").forEach((b) => (b.onclick = () => { $("#request").value = b.textContent; $("#request").focus(); }));
  $("#cancel-btn").onclick = () => state.abort?.abort();

  $("#reply-form").onsubmit = (e) => {
    e.preventDefault();
    const text = $("#reply").value.trim();
    if (!text) return;
    sendReply(text);
  };

  $("#preview-back").onclick = () => renderResult();
  $("#preview-page").onchange = (e) => { pv.page = e.target.value; renderPreview(); };
  $$(".seg button").forEach((b) => (b.onclick = () => { pv.mode = b.dataset.show; renderPreview(); }));
  $("#approve-btn").onclick = approve;
  $("#adjust-btn").onclick = () => {
    const title = state.result.options[pv.index].title;
    renderResult();
    $("#reply-label").textContent = `What would you like to adjust in "${title}"?`;
    $("#reply").value = `About "${title}": `;
    $("#reply").focus();
  };
  $("#merge-btn").onclick = mergeLast;
  $("#pending-refresh").onclick = refreshPending;

  $("#set-provider").onchange = switchProvider;
  $("#set-model").onchange = toggleCustom;
  $("#settings-form").onsubmit = (e) => {
    e.preventDefault();
    saveSettings();
    if (ready()) {
      toast("Saved.");
      goTab("new");
      updatePendingCount();
    } else {
      $("#settings-status").textContent = "Saved. Add both keys to start making changes.";
    }
  };
  $("#test-btn").onclick = testKeys;
  $("#forget-btn").onclick = () => {
    localStorage.removeItem(SETTINGS_KEY);
    settings = loadSettings();
    fillSettings();
    toast("Your keys were removed from this device.");
  };

  goTab("new");
  updatePendingCount();
  if ("serviceWorker" in navigator) navigator.serviceWorker.register("sw.js").catch(() => {});
}

init();
