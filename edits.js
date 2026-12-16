// Turning the AI's proposed edits into real file changes, checking them against
// the house rules, building the preview, and showing the exact differences.

const PROTECTED = new Set(["CNAME"]);

function count(haystack, needle) {
  let n = 0;
  for (let i = haystack.indexOf(needle); i !== -1; i = haystack.indexOf(needle, i + needle.length)) n++;
  return n;
}

function today() {
  const d = new Date();
  return `${d.getFullYear()}${String(d.getMonth() + 1).padStart(2, "0")}${String(d.getDate()).padStart(2, "0")}`;
}

// a -> b, z -> za, zz -> zza: always sorts after the previous label.
function nextSuffix(s) {
  if (!s) return "a";
  const last = s[s.length - 1];
  return last === "z" ? s + "a" : s.slice(0, -1) + String.fromCharCode(last.charCodeAt(0) + 1);
}

const VERSION_RE = /((?:style\.css|site\.js)\?v=)([0-9]{8})([a-z]*)/g;

export function nextVersionLabel(htmlTexts, date = today()) {
  let best = null;
  for (const t of htmlTexts) {
    for (const m of t.matchAll(VERSION_RE)) {
      if (m[2] !== date) continue;
      const s = m[3];
      if (best === null || s.length > best.length || (s.length === best.length && s > best)) best = s;
    }
  }
  return date + nextSuffix(best);
}

/**
 * Apply one option's edits to the site.
 * Returns { files, changes, errors } where files is the full new text of every
 * text file (null when deleted) and changes lists only what differs.
 */
export function applyOption(site, option, attachments = []) {
  const files = { ...site.text };
  const errors = [];
  (option.edits || []).forEach((e, i) => {
    const n = i + 1;
    const file = String(e.file || "").trim().replace(/^\.?\//, "");
    if (!file) return errors.push(`Edit ${n} has no file name.`);
    if (file.includes("/") || file.includes("\\")) return errors.push(`Edit ${n}: "${file}" is in a subfolder; all files must stay in the top folder.`);
    if (PROTECTED.has(file)) return errors.push(`Edit ${n} tries to change CNAME, which must never change.`);
    if (e.action === "create") {
      files[file] = e.replace;
    } else if (e.action === "delete") {
      if (!(file in files) && !site.allPaths.has(file)) return errors.push(`Edit ${n}: "${file}" does not exist.`);
      files[file] = null;
    } else if (e.action === "replace") {
      if (typeof files[file] !== "string") {
        if (site.allPaths.has(file)) return errors.push(`Edit ${n}: "${file}" is not a text file and cannot be edited.`);
        return errors.push(`Edit ${n}: "${file}" does not exist.`);
      }
      if (!e.find) return errors.push(`Edit ${n} in ${file} has nothing to find.`);
      const c = count(files[file], e.find);
      if (c !== 1) {
        const snippet = e.find.length > 120 ? e.find.slice(0, 120) + "…" : e.find;
        return errors.push(`Edit ${n} in ${file}: the text to replace was found ${c} times (it must be found exactly once): ${JSON.stringify(snippet)}`);
      }
      const at = files[file].indexOf(e.find);
      files[file] = files[file].slice(0, at) + e.replace + files[file].slice(at + e.find.length);
    } else {
      errors.push(`Edit ${n} has an unknown action "${e.action}".`);
    }
  });

  // House rule: when style.css or site.js changes, every page gets a new ?v= label.
  const assetsChanged = ["style.css", "site.js"].some((f) => f in site.text && files[f] !== site.text[f]);
  if (assetsChanged) {
    const htmlNames = Object.keys(files).filter((f) => /\.html?$/i.test(f) && typeof files[f] === "string");
    const label = nextVersionLabel(htmlNames.map((f) => files[f]));
    for (const f of htmlNames) files[f] = files[f].replace(VERSION_RE, (_, pre) => pre + label);
  }

  const changes = {};
  for (const [path, content] of Object.entries(files)) {
    if (content === null) changes[path] = { deleted: true };
    else if (content !== site.text[path]) changes[path] = { text: content };
  }
  for (const a of attachments) changes[a.name] = { base64: a.base64, attachment: true };
  return { files, changes, errors };
}

export function pagesFor(site, applied) {
  const all = Object.keys(applied.files).filter((f) => /\.html?$/i.test(f) && applied.files[f] !== null);
  const changedPages = all.filter((f) => applied.changes[f] && !applied.changes[f].deleted);
  // If only CSS or JS changed, every page changed; start on the home page.
  const order = (f) => (f === "index.html" ? "" : f);
  const realChanged = changedPages.filter((f) => applied.files[f].replace(VERSION_RE, "") !== (site.text[f] || "").replace(VERSION_RE, ""));
  const primary = realChanged.length ? realChanged : ["index.html"].filter((f) => all.includes(f));
  const rest = all.filter((f) => !primary.includes(f)).sort((a, b) => order(a).localeCompare(order(b)));
  return { primary, all: [...primary, ...rest] };
}

const esc = (s) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

function toB64(text) {
  const bytes = new TextEncoder().encode(text);
  let bin = "";
  for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
  return btoa(bin);
}

// Clicking a link inside the preview switches the preview page instead of leaving.
const NAV_SCRIPT = `<script>document.addEventListener("click",function(e){var a=e.target.closest&&e.target.closest("a[href]");if(!a)return;var h=a.getAttribute("href");if(!h||h.charAt(0)==="#")return;e.preventDefault();var p=h.split("#")[0].split("?")[0].replace(/^https?:\\/\\/[^/]+/,"").replace(/^\\.?\\//,"");if(p===""||p==="/")p="index.html";if(/^[\\w.-]+\\.html?$/.test(p))parent.postMessage({studioNav:p},"*");},true);<\/script>`;

/** Build a self-contained page for the preview frame. */
export function buildPreview(page, files, attachments, assetBase, originalHtml) {
  let html = files[page];
  // Mark the first changed spot so the preview can scroll straight to it.
  if (typeof html === "string" && typeof originalHtml === "string" && html !== originalHtml) {
    const clean = (t) => t.replace(VERSION_RE, "");
    const a = clean(originalHtml), b = clean(html);
    let i = 0;
    while (i < a.length && i < b.length && a[i] === b[i]) i++;
    if (i < b.length || i < a.length) {
      const bodyAt = html.search(/<body[^>]*>/i);
      const at = html.lastIndexOf("<", Math.min(i + (html.length - b.length), html.length - 1));
      if (bodyAt !== -1 && at > bodyAt && html[at + 1] !== "/") html = html.slice(0, at) + '<i id="studio-change" style="display:block;height:0"></i>' + html.slice(at);
    }
  }
  if (typeof html !== "string") return "<p style='font:16px Georgia;padding:20px'>This page is removed in this change.</p>";
  const css = files["style.css"];
  const js = files["site.js"];
  if (typeof css === "string") {
    html = html.replace(/<link\b[^>]*href=["']\/?style\.css[^"']*["'][^>]*>/i, () => `<style>${css.replace(/<\/style/gi, "<\\/style")}</style>`);
  }
  if (typeof js === "string") {
    html = html.replace(/<script\b([^>]*)src=["']\/?site\.js[^"']*["']([^>]*)><\/script>/i, (_, a, b) => `<script${a}src="data:text/javascript;base64,${toB64(js)}"${b}></script>`);
  }
  // New photos are not on the website yet, so show them from this device.
  for (const a of attachments) {
    const data = `data:${a.mime};base64,${a.base64}`;
    const name = a.name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    html = html.replace(new RegExp(`(["'(]\\/?)${name}(?=["')?#])`, "g"), (_, p) => p.replace("/", "") + data);
  }
  const head = `<base href="${esc(assetBase)}">${NAV_SCRIPT}<script>addEventListener("load",function(){var m=document.getElementById("studio-change");if(m){var el=m.nextElementSibling||m.parentElement;var r=(el||m).getBoundingClientRect();window.scrollTo(0,Math.max(0,r.top+window.scrollY-innerHeight/4));}});<\/script>`;
  html = /<head[^>]*>/i.test(html) ? html.replace(/<head[^>]*>/i, (m) => m + head) : head + html;
  return html;
}

// ---- Exact changes (a line-by-line comparison) ----

function lineDiff(a, b) {
  const A = a.split("\n");
  const B = b.split("\n");
  // Trim the shared start and end first; most edits are small.
  let s = 0;
  while (s < A.length && s < B.length && A[s] === B[s]) s++;
  let ea = A.length, eb = B.length;
  while (ea > s && eb > s && A[ea - 1] === B[eb - 1]) { ea--; eb--; }
  const a2 = A.slice(s, ea), b2 = B.slice(s, eb);
  const n = a2.length, m = b2.length;
  const ops = [];
  if (n * m > 4_000_000) {
    a2.forEach((l) => ops.push(["-", l]));
    b2.forEach((l) => ops.push(["+", l]));
  } else {
    const L = Array.from({ length: n + 1 }, () => new Uint32Array(m + 1));
    for (let i = n - 1; i >= 0; i--) for (let j = m - 1; j >= 0; j--) L[i][j] = a2[i] === b2[j] ? L[i + 1][j + 1] + 1 : Math.max(L[i + 1][j], L[i][j + 1]);
    let i = 0, j = 0;
    while (i < n && j < m) {
      if (a2[i] === b2[j]) { ops.push([" ", a2[i]]); i++; j++; }
      else if (L[i + 1][j] >= L[i][j + 1]) ops.push(["-", a2[i++]]);
      else ops.push(["+", b2[j++]]);
    }
    while (i < n) ops.push(["-", a2[i++]]);
    while (j < m) ops.push(["+", b2[j++]]);
  }
  const before = A.slice(Math.max(0, s - 2), s).map((l) => [" ", l]);
  const after = A.slice(ea, ea + 2).map((l) => [" ", l]);
  return { ops: [...before, ...ops, ...after], skippedStart: Math.max(0, s - 2), skippedEnd: Math.max(0, A.length - ea - 2) };
}

export function renderDiff(site, applied) {
  const out = [];
  for (const [path, c] of Object.entries(applied.changes)) {
    out.push(`<h3>${esc(path)}</h3>`);
    if (c.attachment) { out.push(`<div class="gap">New file you attached</div>`); continue; }
    if (c.deleted) { out.push(`<div class="ln del">This file is removed.</div>`); continue; }
    const { ops, skippedStart, skippedEnd } = lineDiff(site.text[path] ?? "", c.text);
    if (skippedStart) out.push(`<div class="gap">… ${skippedStart} unchanged lines …</div>`);
    const line = ([op, text]) => out.push(`<div class="ln ${op === "+" ? "add" : op === "-" ? "del" : ""}">${esc(text) || "&nbsp;"}</div>`);
    for (let k = 0; k < ops.length; ) {
      if (ops[k][0] !== " ") { line(ops[k++]); continue; }
      let e = k;
      while (e < ops.length && ops[e][0] === " ") e++;
      const run = ops.slice(k, e);
      if (run.length > 6) {
        run.slice(0, 2).forEach(line);
        out.push(`<div class="gap">… ${run.length - 4} unchanged lines …</div>`);
        run.slice(-2).forEach(line);
      } else run.forEach(line);
      k = e;
    }
    if (skippedEnd) out.push(`<div class="gap">… ${skippedEnd} unchanged lines …</div>`);
  }
  return out.join("");
}
