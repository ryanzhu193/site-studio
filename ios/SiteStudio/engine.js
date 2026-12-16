// Site Studio editing engine.
// Plain JavaScript with no dependencies. The iPhone/iPad app runs it with Apple's
// built-in JavaScriptCore; the same file is tested on a computer with Node.
// Every edit is made by this tested code. The AI only fills in a form ("an action").
//
// Public functions (all take and return plain JSON-friendly objects):
//   SiteEngine.summarize(files)                -> what is on the site, with ids
//   SiteEngine.apply(files, action, options)   -> { changes, summary, errors, pages }
//   SiteEngine.preview(page, files, attachments, assetBase, originalHtml) -> HTML
//   SiteEngine.diff(files, changes)            -> HTML listing the exact changes
//   SiteEngine.actionKinds                     -> the list of supported actions
// `files` maps file names to their text, e.g. { "about.html": "<!DOCTYPE html>..." }.

(function (root) {
  "use strict";

  const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
  const ENTITIES = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: "\u00a0", rsquo: "\u2019", lsquo: "\u2018", rdquo: "\u201d", ldquo: "\u201c", ndash: "\u2013", mdash: "\u2014", hellip: "\u2026", eacute: "é", egrave: "è", ecirc: "ê", aacute: "á", agrave: "à", acirc: "â", iacute: "í", oacute: "ó", ocirc: "ô", uacute: "ú", uuml: "ü", ouml: "ö", auml: "ä", ccedil: "ç", ntilde: "ñ", szlig: "ß" };

  function decode(s) {
    return String(s)
      .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
      .replace(/&#x([0-9a-f]+);/gi, (_, n) => String.fromCodePoint(parseInt(n, 16)))
      .replace(/&([a-z]+);/gi, (m, n) => (n in ENTITIES ? ENTITIES[n] : m));
  }
  function esc(s) {
    return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  }
  function escAttr(s) {
    return esc(s).replace(/"/g, "&quot;");
  }
  function stripTags(s) {
    return decode(String(s).replace(/<[^>]*>/g, "")).replace(/\s+/g, " ").trim();
  }
  function clean(s) {
    return String(s == null ? "" : s).replace(/\s+/g, " ").trim();
  }

  // ---------- Dates ----------

  // Accepts "2027-03-14", "14 March 2027", "March 14, 2027", "14 Mar 2027".
  function parseDate(s) {
    s = clean(decode(s));
    let m = s.match(/^(\d{4})-(\d{1,2})-(\d{1,2})$/);
    if (m) return valid(+m[1], +m[2], +m[3]);
    m = s.match(/^(\d{1,2})\s+([A-Za-z]+)\.?,?\s+(\d{4})$/);
    if (m) return valid(+m[3], monthIndex(m[2]), +m[1]);
    m = s.match(/^([A-Za-z]+)\.?\s+(\d{1,2}),?\s+(\d{4})$/);
    if (m) return valid(+m[3], monthIndex(m[1]), +m[2]);
    return null;
  }
  function monthIndex(name) {
    const n = name.toLowerCase().slice(0, 3);
    const i = MONTHS.findIndex((x) => x.toLowerCase().startsWith(n));
    return i + 1;
  }
  function valid(y, mo, d) {
    if (!(y > 1900 && mo >= 1 && mo <= 12 && d >= 1 && d <= 31)) return null;
    const dt = new Date(Date.UTC(y, mo - 1, d));
    if (dt.getUTCMonth() !== mo - 1) return null;
    return { y, m: mo, d, key: y * 10000 + mo * 100 + d };
  }
  function formatDate(p) {
    return `${p.d} ${MONTHS[p.m - 1]} ${p.y}`;
  }
  function isoDate(p) {
    return `${p.y}-${String(p.m).padStart(2, "0")}-${String(p.d).padStart(2, "0")}`;
  }
  function todayKey(today) {
    const p = today ? parseDate(today) : null;
    if (p) return p.key;
    const d = new Date();
    return d.getFullYear() * 10000 + (d.getMonth() + 1) * 100 + d.getDate();
  }

  // ---------- Performances ----------

  const PERF_PAGE = "performances.html";
  const TICKET_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><path d="M4 6h16a1 1 0 0 1 1 1v3a2 2 0 0 0 0 4v3a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1v-3a2 2 0 0 0 0-4V7a1 1 0 0 1 1-1z"/><path d="M15 7.5v1.5M15 11.25v1.5M15 15v1.5"/></svg>';

  // Finds the <ul class="perf-list"> inside a panel and splits it into items.
  // Each item starts with a line "<li>" and ends with a line "</li>", as on the site.
  function perfList(html, panelId) {
    const panelAt = html.indexOf(`id="${panelId}"`);
    if (panelAt < 0) return null;
    const open = html.indexOf('<ul class="perf-list">', panelAt);
    if (open < 0) return null;
    const bodyStart = open + '<ul class="perf-list">'.length;
    // The list ends at the first "</ul>" that starts a line after the opening.
    const close = html.indexOf("\n</ul>", bodyStart);
    if (close < 0) return null;
    const body = html.slice(bodyStart, close);
    const items = [];
    const re = /\n<li>\n([\s\S]*?)\n<\/li>(?=\n|$)/g;
    let m;
    while ((m = re.exec(body))) items.push({ raw: m[0], inner: m[1] });
    return { start: bodyStart, end: close, body, items };
  }

  function field(inner, re) {
    const m = inner.match(re);
    return m ? m[1] : "";
  }

  function parsePerf(inner) {
    const date = stripTags(field(inner, /<p class="d">([\s\S]*?)<\/p>/));
    const progHtml = field(inner, /<ul class="prog">([\s\S]*?)<\/ul>/);
    const programme = [];
    const liRe = /<li([^>]*)>([\s\S]*?)<\/li>/g;
    let m;
    while ((m = liRe.exec(progHtml))) programme.push(/class="iv"/.test(m[1]) ? "***" : stripTags(m[2]));
    const tix = inner.match(/<a class="tix" href="([^"]*)"/);
    const extra = inner.replace(/<p class="(d|lbl|venue|ens)">[\s\S]*?<\/p>|<h3 class="city">[\s\S]*?<\/h3>|<ul class="prog">[\s\S]*?<\/ul>|<a class="tix"[\s\S]*?<\/a>/g, "").trim();
    return {
      date,
      city: stripTags(field(inner, /<h3 class="city">([\s\S]*?)<\/h3>/)),
      venue: stripTags(field(inner, /<p class="venue">([\s\S]*?)<\/p>/)),
      programme,
      ensemble: stripTags(field(inner, /<p class="ens">([\s\S]*?)<\/p>/)),
      ticketsUrl: tix ? decode(tix[1]) : "",
      hasExtra: extra.length > 0,
    };
  }

  function perfId(p, list, index) {
    const d = parseDate(p.date);
    const slug = clean(p.city).toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
    return `${list}:${d ? isoDate(d) : "x" + index}:${slug || index}`;
  }

  function readPerformances(files) {
    const html = files[PERF_PAGE];
    if (typeof html !== "string") return null;
    const out = {};
    for (const [key, panel] of [["upcoming", "upcoming-list"], ["past", "past-list"]]) {
      const list = perfList(html, panel);
      if (!list) return null;
      out[key] = list.items.map((it, i) => {
        const p = parsePerf(it.inner);
        return Object.assign({ id: perfId(p, key, i), list: key }, p);
      });
    }
    return out;
  }

  // Programme lines follow the house style; the app passes them through as written.
  function progItem(text) {
    const t = clean(text);
    if (!t) return "";
    if (/^\*{3}$|^interval$/i.test(t)) return '<li class="iv" aria-label="Interval">***</li>';
    return `<li>${esc(t)}</li>`;
  }

  function perfHtml(p, list) {
    const d = parseDate(p.date);
    const date = d ? formatDate(d) : clean(p.date);
    const lines = ["<li>", `<p class="d">${esc(date)}</p>`, `<h3 class="city">${esc(clean(p.city))}</h3>`];
    if (clean(p.venue)) lines.push(`<p class="venue">${esc(clean(p.venue))}</p>`);
    const prog = (p.programme || []).map(progItem).filter(Boolean);
    if (prog.length) {
      lines.push('<p class="lbl">Programme</p>');
      lines.push(`<ul class="prog">${prog.join("")}</ul>`);
    }
    if (clean(p.ensemble)) lines.push(`<p class="ens">${esc(clean(p.ensemble))}</p>`);
    // Past performances don't show ticket links.
    if (list === "upcoming" && clean(p.ticketsUrl)) {
      lines.push(`<a class="tix" href="${escAttr(clean(p.ticketsUrl))}" target="_blank" rel="noopener">${TICKET_SVG}Tickets<span class="sr-only"> for ${esc(date)} (opens in a new tab)</span></a>`);
    }
    lines.push("</li>");
    return "\n" + lines.join("\n");
  }

  // Rebuilds both lists: upcoming soonest first, past most recent first.
  // Items the engine didn't change keep their exact original HTML.
  function writePerformances(html, upcoming, past) {
    const sortKey = (p) => (parseDate(p.date) || { key: 0 }).key;
    const up = upcoming.slice().sort((a, b) => sortKey(a) - sortKey(b));
    const pa = past.slice().sort((a, b) => sortKey(b) - sortKey(a));
    let out = html;
    for (const [panel, items, list] of [["past-list", pa, "past"], ["upcoming-list", up, "upcoming"]]) {
      const l = perfList(out, panel);
      const body = items.map((p) => (p.raw && p.list === list ? p.raw : perfHtml(p, list))).join("");
      out = out.slice(0, l.start) + body + out.slice(l.end);
    }
    return out;
  }

  function loadPerfsForEdit(files) {
    const html = files[PERF_PAGE];
    const out = { upcoming: [], past: [] };
    for (const [key, panel] of [["upcoming", "upcoming-list"], ["past", "past-list"]]) {
      const list = perfList(html, panel);
      list.items.forEach((it, i) => {
        const p = parsePerf(it.inner);
        out[key].push(Object.assign({ id: perfId(p, key, i), list: key, raw: it.raw }, p));
      });
    }
    return out;
  }

  // ---------- Recordings ----------

  const REC_PAGE = "recordings.html";
  const REC_RE = /<figure><div class="video"><iframe src="https:\/\/www\.youtube-nocookie\.com\/embed\/([\w-]+)"[\s\S]*?<\/figure>/g;

  function readRecordings(files) {
    const html = files[REC_PAGE];
    if (typeof html !== "string") return [];
    const out = [];
    let m;
    REC_RE.lastIndex = 0;
    while ((m = REC_RE.exec(html))) {
      out.push({
        id: "rec:" + m[1],
        youtubeId: m[1],
        title: stripTags(field(m[0], /<h3>([\s\S]*?)<\/h3>/)),
        subtitle: stripTags(field(m[0], /<small>([\s\S]*?)<\/small>/)),
        raw: m[0],
      });
    }
    return out;
  }

  function youtubeId(url) {
    const s = clean(url);
    const m = s.match(/(?:youtu\.be\/|v=|\/embed\/|\/shorts\/|\/live\/)([\w-]{11})/) || s.match(/^([\w-]{11})$/);
    return m ? m[1] : "";
  }

  function recordingHtml(id, title, subtitle) {
    const t = esc(clean(title));
    const sub = clean(subtitle) ? `<small><em>${esc(clean(subtitle))}</em></small>` : "";
    return `<figure><div class="video"><iframe src="https://www.youtube-nocookie.com/embed/${id}" title="${escAttr(clean(title))}, video" loading="lazy" allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div><figcaption><h3>${t}</h3>${sub}</figcaption></figure>`;
  }

  // ---------- Text blocks (headings and paragraphs inside <main>) ----------

  const SKIP_CLASS = /\b(d|city|venue|lbl|ens|note|filter-lbl|sr-only|follow)\b/;

  function mainRange(html) {
    const a = html.search(/<main\b[^>]*>/i);
    const b = html.search(/<\/main>/i);
    if (a < 0 || b < 0) return null;
    return { start: html.indexOf(">", a) + 1, end: b };
  }

  function readTextBlocks(files) {
    const out = [];
    for (const page of Object.keys(files).filter((f) => /\.html$/.test(f)).sort()) {
      const html = files[page];
      const r = mainRange(html);
      if (!r) continue;
      const main = html.slice(r.start, r.end);
      // Lists of concerts, videos, photos, downloads and the form have their own actions.
      const blocked = [];
      for (const re of [/<ul class="perf-list">[\s\S]*?\n<\/ul>/g, /<div class="videos">[\s\S]*?\n<\/div>/g, /<ul class="gallery">[\s\S]*?<\/ul>/g, /<div class="kit-cols">[\s\S]*?\n<\/div>/g, /<form\b[\s\S]*?<\/form>/g, /<div class="comps">[\s\S]*?<\/div><\/div>/g]) {
        let m;
        while ((m = re.exec(main))) blocked.push([m.index, m.index + m[0].length]);
      }
      const re = /<(h1|h2|h3|p)\b([^>]*)>([\s\S]*?)<\/\1>/g;
      let m;
      let n = 0;
      while ((m = re.exec(main))) {
        const at = m.index;
        if (blocked.some(([a, b]) => at >= a && at < b)) continue;
        const cls = (m[2].match(/class="([^"]*)"/) || [, ""])[1];
        if (SKIP_CLASS.test(cls)) continue;
        const text = stripTags(m[3]);
        if (!text) continue;
        n++;
        out.push({ id: `${page}#${n}`, page, tag: m[1], text, inner: m[3], offset: r.start + at, length: m[0].length, open: `<${m[1]}${m[2]}>` });
      }
    }
    return out;
  }

  // Only simple inline formatting is allowed in edited text.
  function sanitizeInline(html) {
    let s = String(html).trim();
    const allowed = /^(em|strong|i|b|br|a|span)$/i;
    let ok = true;
    s = s.replace(/<\/?([a-z0-9]+)([^>]*)>/gi, (tag, name, attrs) => {
      if (!allowed.test(name)) { ok = false; return ""; }
      if (/^a$/i.test(name) && !tag.startsWith("</")) {
        const href = (attrs.match(/href="([^"]*)"/) || [, ""])[1];
        if (!/^(https?:|mailto:|[\w.-]+\.(html|pdf)$)/.test(href)) return "";
        const ext = /^https?:/.test(href) ? ' target="_blank" rel="noopener"' : "";
        return `<a href="${href}"${ext}>`;
      }
      if (/^span$/i.test(name) && !tag.startsWith("</")) return "<span>";
      return tag.replace(/\s+[^>]*?(\/?)>$/, "$1>");
    });
    // Escape stray ampersands and angle brackets that aren't part of tags or entities.
    s = s.replace(/&(?!#?\w+;)/g, "&amp;");
    return { html: s, ok };
  }

  // ---------- Photos ----------

  function readPhotos(files) {
    const out = [];
    for (const page of Object.keys(files).filter((f) => /\.html$/.test(f)).sort()) {
      const html = files[page];
      const r = mainRange(html);
      if (!r) continue;
      const main = html.slice(r.start, r.end).replace(/<ul class="gallery">[\s\S]*?<\/ul>/g, "");
      const seen = new Set();
      const re = /<img\b([^>]*)>/g;
      let m;
      while ((m = re.exec(main))) {
        const src = (m[1].match(/src="([^"]*)"/) || [, ""])[1];
        if (!src || /^(data:|https?:)/.test(src) || seen.has(src)) continue;
        seen.add(src);
        const alt = decode((m[1].match(/alt="([^"]*)"/) || [, ""])[1]);
        out.push({ id: `${page}|${src}`, page, src, alt });
      }
    }
    return out;
  }

  // ---------- Media kit downloads ----------

  const KIT_PAGE = "media-kit.html";

  function readDocuments(files) {
    const html = files[KIT_PAGE];
    if (typeof html !== "string") return [];
    const out = [];
    const re = /<div class="kit-group"><h3>([\s\S]*?)<\/h3><ul class="kit">([\s\S]*?)<\/ul><\/div>/g;
    let m;
    while ((m = re.exec(html))) {
      const group = stripTags(m[1]);
      const liRe = /<li><span>([\s\S]*?)<\/span><small>([\s\S]*?)<\/small><\/li>/g;
      let l;
      while ((l = liRe.exec(m[2]))) {
        const filesIn = [];
        const aRe = /<a href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/g;
        let a;
        while ((a = aRe.exec(l[2]))) filesIn.push({ file: a[1], label: stripTags(a[2]) });
        out.push({ id: `doc:${filesIn[0] ? filesIn[0].file : stripTags(l[1])}`, group, label: stripTags(l[1]), files: filesIn });
      }
    }
    return out;
  }

  // ---------- Version labels (house rule) ----------

  const VERSION_RE = /((?:style\.css|site\.js)\?v=)([0-9]{8})([a-z]*)/g;
  function nextSuffix(s) {
    if (!s) return "a";
    const last = s[s.length - 1];
    return last === "z" ? s + "a" : s.slice(0, -1) + String.fromCharCode(last.charCodeAt(0) + 1);
  }
  function nextVersionLabel(texts, date) {
    let best = null;
    for (const t of texts) {
      VERSION_RE.lastIndex = 0;
      let m;
      while ((m = VERSION_RE.exec(t))) {
        if (m[2] !== date) continue;
        if (best === null || m[3].length > best.length || (m[3].length === best.length && m[3] > best)) best = m[3];
      }
    }
    return date + nextSuffix(best);
  }

  // ---------- Summary for the AI and the forms ----------

  function summarize(files) {
    const perfs = readPerformances(files);
    const recs = readRecordings(files);
    return {
      performances: perfs ? { upcoming: perfs.upcoming, past: perfs.past } : null,
      recordings: recs.map(({ raw, ...r }) => r),
      textBlocks: readTextBlocks(files).map(({ id, page, tag, text, inner }) => ({ id, page, tag, text, inner })),
      photos: readPhotos(files),
      documents: readDocuments(files),
      documentGroups: [...new Set(readDocuments(files).map((d) => d.group))],
      pages: Object.keys(files).filter((f) => /\.html$/.test(f)).sort(),
    };
  }

  // A short text version for the on-device AI, which can only read about 4,000 tokens.
  function briefFor(files, today) {
    const s = summarize(files);
    const lines = [];
    const short = (t, n) => (t.length > n ? t.slice(0, n - 1) + "…" : t);
    if (s.performances) {
      lines.push("UPCOMING CONCERTS:");
      for (const p of s.performances.upcoming) lines.push(`- ${p.id} | ${p.date} | ${p.city} | ${p.venue}`);
      if (!s.performances.upcoming.length) lines.push("- (none)");
      lines.push("RECENT PAST CONCERTS:");
      for (const p of s.performances.past.slice(0, 6)) lines.push(`- ${p.id} | ${p.date} | ${p.city} | ${p.venue}`);
    }
    lines.push("VIDEOS:");
    for (const r of s.recordings) lines.push(`- ${r.id} | ${r.title}`);
    lines.push("TEXT ON PAGES:");
    for (const b of s.textBlocks) lines.push(`- ${b.id} | ${b.tag} | ${short(b.text, 70)}`);
    lines.push("PHOTOS:");
    for (const p of s.photos) lines.push(`- ${p.id} | ${short(p.alt, 50)}`);
    lines.push("MEDIA KIT DOWNLOADS:");
    for (const d of s.documents) lines.push(`- ${d.id} | ${d.group}: ${d.label}`);
    return lines.join("\n");
  }

  // ---------- Actions ----------

  const ACTION_KINDS = [
    { kind: "addPerformance", label: "Add a concert" },
    { kind: "editPerformance", label: "Change a concert" },
    { kind: "removePerformance", label: "Remove a concert" },
    { kind: "movePastPerformances", label: "Move finished concerts to Past" },
    { kind: "addRecording", label: "Add a video" },
    { kind: "removeRecording", label: "Remove a video" },
    { kind: "editText", label: "Change some text" },
    { kind: "replacePhoto", label: "Replace a photo" },
    { kind: "addDocument", label: "Add a download to the Media Kit" },
    { kind: "updateDocument", label: "Replace a Media Kit file" },
  ];

  function apply(files, action, options) {
    options = options || {};
    const a = action || {};
    const out = Object.assign({}, files);
    const errors = [];
    const notes = [];
    let summary = "";
    let focusPage = null;
    const attachments = options.attachments || []; // [{ name, mime, base64, width, height }]
    const attachment = (name) => attachments.find((x) => x.name === name) || null;

    switch (a.kind) {
      case "addPerformance":
      case "editPerformance":
      case "removePerformance":
      case "movePastPerformances": {
        if (typeof files[PERF_PAGE] !== "string" || !readPerformances(files)) { errors.push("The Performances page isn't in the expected layout, so concerts can't be changed automatically."); break; }
        const lists = loadPerfsForEdit(files);
        const all = lists.upcoming.concat(lists.past);
        focusPage = PERF_PAGE;
        const tk = todayKey(options.today);
        if (a.kind === "addPerformance" || a.kind === "editPerformance") {
          const d = parseDate(a.date);
          if (!d) { errors.push("Please give the concert's date (day, month and year)."); break; }
          if (!clean(a.city)) { errors.push("Please give the city."); break; }
          const fresh = {
            date: formatDate(d), city: clean(a.city), venue: clean(a.venue),
            programme: (a.programme || []).map(clean).filter(Boolean),
            ensemble: clean(a.ensemble), ticketsUrl: clean(a.ticketsUrl),
          };
          if (fresh.ticketsUrl && !/^https?:\/\//.test(fresh.ticketsUrl)) fresh.ticketsUrl = "https://" + fresh.ticketsUrl;
          const list = d.key >= tk ? "upcoming" : "past";
          fresh.list = list;
          if (a.kind === "editPerformance") {
            const idx = all.findIndex((p) => p.id === a.target);
            if (idx < 0) { errors.push("Couldn't find that concert on the site."); break; }
            all.splice(idx, 1);
            summary = `Updates the ${fresh.date} concert in ${fresh.city}.`;
          } else {
            if (all.some((p) => (parseDate(p.date) || {}).key === d.key && clean(p.city).toLowerCase() === fresh.city.toLowerCase()))
              notes.push("There is already a concert on that date in that city. Check this isn't a duplicate.");
            summary = `Adds ${fresh.date}, ${fresh.city}${fresh.venue ? ", " + fresh.venue : ""} to ${list === "upcoming" ? "Upcoming" : "Past"} performances.`;
          }
          if (list === "past" && fresh.ticketsUrl) notes.push("Past concerts don't show a Tickets button, so the ticket link was left out.");
          if (!fresh.programme.length) notes.push("No programme was given, so none is shown.");
          all.push(fresh);
        } else if (a.kind === "removePerformance") {
          const idx = all.findIndex((p) => p.id === a.target);
          if (idx < 0) { errors.push("Couldn't find that concert on the site."); break; }
          const [gone] = all.splice(idx, 1);
          summary = `Removes the ${gone.date} concert in ${gone.city}.`;
        } else {
          let moved = 0;
          for (const p of all) {
            if (p.list === "upcoming" && (parseDate(p.date) || { key: Infinity }).key < tk) {
              p.list = "past";
              delete p.raw; // rebuilt without the Tickets button
              moved++;
            }
          }
          if (!moved) { errors.push("No upcoming concerts have finished yet, so there's nothing to move."); break; }
          summary = `Moves ${moved} finished concert${moved > 1 ? "s" : ""} to Past performances.`;
        }
        out[PERF_PAGE] = writePerformances(files[PERF_PAGE], all.filter((p) => p.list === "upcoming"), all.filter((p) => p.list === "past"));
        break;
      }

      case "addRecording": {
        const html = files[REC_PAGE];
        const id = youtubeId(a.url);
        if (!id) { errors.push("Please give a YouTube link for the video."); break; }
        if (!clean(a.title)) { errors.push("Please give the video a title."); break; }
        if (typeof html !== "string" || html.indexOf('<div class="videos">\n') < 0) { errors.push("The Recordings page isn't in the expected layout."); break; }
        if (readRecordings(files).some((r) => r.youtubeId === id)) { errors.push("That video is already on the Recordings page."); break; }
        const at = html.indexOf('<div class="videos">\n') + '<div class="videos">\n'.length;
        out[REC_PAGE] = html.slice(0, at) + recordingHtml(id, a.title, a.subtitle) + "\n" + html.slice(at);
        summary = `Adds the video "${clean(a.title)}" at the top of the Recordings page.`;
        focusPage = REC_PAGE;
        break;
      }

      case "removeRecording": {
        const rec = readRecordings(files).find((r) => r.id === a.target);
        if (!rec) { errors.push("Couldn't find that video on the site."); break; }
        out[REC_PAGE] = files[REC_PAGE].replace(rec.raw + "\n", "").replace(rec.raw, "");
        summary = `Removes the video "${rec.title}".`;
        focusPage = REC_PAGE;
        break;
      }

      case "editText": {
        const block = readTextBlocks(files).find((b) => b.id === a.target);
        if (!block) { errors.push("Couldn't find that text on the site."); break; }
        const s = sanitizeInline(a.text || "");
        if (!stripTags(s.html)) { errors.push("The new text is empty."); break; }
        if (!s.ok) notes.push("Some formatting in the new text wasn't allowed and was removed.");
        const html = files[block.page];
        const closing = `</${block.tag}>`;
        out[block.page] = html.slice(0, block.offset) + block.open + s.html + closing + html.slice(block.offset + block.length);
        summary = `Changes this text on the ${pageLabel(block.page)} page: "${shorten(block.text, 60)}"`;
        focusPage = block.page;
        break;
      }

      case "replacePhoto": {
        const photo = readPhotos(files).find((p) => p.id === a.target);
        const file = attachment(a.file);
        if (!photo) { errors.push("Couldn't find that photo on the site."); break; }
        if (!file) { errors.push("Please attach the new photo."); break; }
        let html = files[photo.page];
        const r = mainRange(html);
        let main = html.slice(r.start, r.end);
        main = main.replace(/<img\b[^>]*>/g, (tag) => {
          if (tag.indexOf(`src="${photo.src}"`) < 0) return tag;
          let t = tag.replace(`src="${photo.src}"`, `src="${file.name}"`);
          if (clean(a.alt)) t = t.replace(/alt="[^"]*"/, `alt="${escAttr(clean(a.alt))}"`);
          if (file.width && file.height) t = t.replace(/width="\d+"/, `width="${file.width}"`).replace(/height="\d+"/, `height="${file.height}"`);
          return t;
        });
        html = html.slice(0, r.start) + main + html.slice(r.end);
        // Keep the link-preview image in step when the home page photo changes.
        html = html.split(`/${photo.src}"`).join(`/${file.name}"`);
        out[photo.page] = html;
        summary = `Replaces the photo on the ${pageLabel(photo.page)} page with ${file.name}.`;
        if (/credit/.test(html.slice(r.start, r.end))) notes.push("The page still credits the old photographer. Change that text too if the new photo is by someone else.");
        focusPage = photo.page;
        break;
      }

      case "addDocument": {
        const html = files[KIT_PAGE];
        const file = attachment(a.file);
        if (!file) { errors.push("Please attach the file to add."); break; }
        if (!clean(a.label)) { errors.push("Please give the download a name."); break; }
        if (typeof html !== "string" || html.indexOf('<div class="kit-cols">') < 0) { errors.push("The Media Kit page isn't in the expected layout."); break; }
        const kind = (file.name.split(".").pop() || "file").toUpperCase().replace("DOCX", "Word").replace("DOC", "Word");
        const li = `<li><span>${esc(clean(a.label))}</span><small><a href="${escAttr(file.name)}" download>${esc(kind)}</a></small></li>`;
        const group = clean(a.group) || "Documents";
        const re = new RegExp(`(<div class="kit-group"><h3>${group.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}</h3><ul class="kit">[\\s\\S]*?)(</ul></div>)`, "i");
        if (re.test(html)) {
          out[KIT_PAGE] = html.replace(re, (_, a1, a2) => a1 + li + a2);
        } else {
          const end = html.indexOf("\n</div>", html.indexOf('<div class="kit-cols">'));
          out[KIT_PAGE] = html.slice(0, end) + `\n<div class="kit-group"><h3>${esc(group)}</h3><ul class="kit">${li}</ul></div>` + html.slice(end);
        }
        summary = `Adds "${clean(a.label)}" to the Media Kit under ${group}.`;
        focusPage = KIT_PAGE;
        break;
      }

      case "updateDocument": {
        const doc = readDocuments(files).find((d) => d.id === a.target);
        const file = attachment(a.file);
        if (!doc) { errors.push("Couldn't find that download."); break; }
        if (!file) { errors.push("Please attach the new file."); break; }
        const old = doc.files.find((f) => f.file.split(".").pop().toLowerCase() === file.name.split(".").pop().toLowerCase());
        if (!old) { errors.push(`The new file is a different type from the current ones (${doc.files.map((f) => f.label).join(", ")}).`); break; }
        summary = `Replaces the ${old.label} of "${doc.label}" with the file you attached (same web address, so links keep working).`;
        focusPage = KIT_PAGE;
        return finish(files, out, { [old.file]: { base64: file.base64, attachment: true } }, summary, errors, notes, focusPage);
      }

      default:
        errors.push("This app can't make that kind of change yet.");
    }

    const extra = {};
    for (const at of attachments) {
      const used = Object.keys(out).some((f) => typeof out[f] === "string" && out[f] !== files[f] && out[f].indexOf(at.name) >= 0);
      if (used) extra[at.name] = { base64: at.base64, attachment: true };
    }
    return finish(files, out, extra, summary, errors, notes, focusPage);
  }

  function finish(files, out, extra, summary, errors, notes, focusPage) {
    if (errors.length) return { changes: {}, summary: "", errors, notes, pages: [] };
    // House rule: when style.css or site.js changes, every page gets a new ?v= label.
    if (["style.css", "site.js"].some((f) => f in files && out[f] !== files[f])) {
      const d = new Date();
      const date = `${d.getFullYear()}${String(d.getMonth() + 1).padStart(2, "0")}${String(d.getDate()).padStart(2, "0")}`;
      const pages = Object.keys(out).filter((f) => /\.html$/.test(f));
      const label = nextVersionLabel(pages.map((f) => out[f]), date);
      for (const f of pages) out[f] = out[f].replace(VERSION_RE, (_, pre) => pre + label);
    }
    const changes = {};
    for (const f of Object.keys(out)) if (f === "CNAME" ? false : out[f] !== files[f]) changes[f] = { text: out[f] };
    Object.assign(changes, extra);
    if (!Object.keys(changes).length) return { changes: {}, summary: "", errors: ["Nothing would change."], notes, pages: [] };
    const pages = Object.keys(changes).filter((f) => /\.html$/.test(f));
    if (focusPage && pages.indexOf(focusPage) < 0) pages.unshift(focusPage);
    return { changes, summary, errors: [], notes, pages: focusPage ? [focusPage].concat(pages.filter((p) => p !== focusPage)) : pages };
  }

  function pageLabel(f) {
    if (f === "index.html") return "Home";
    return f.replace(/\.html$/, "").replace(/-/g, " ").replace(/\b\w/g, (c) => c.toUpperCase());
  }
  function shorten(t, n) {
    return t.length > n ? t.slice(0, n - 1) + "…" : t;
  }

  // ---------- Preview ----------

  // Base64 for UTF-8 text, written out because JavaScriptCore has no btoa().
  const B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  function toB64(text) {
    const bin = unescape(encodeURIComponent(text));
    let out = "";
    for (let i = 0; i < bin.length; i += 3) {
      const a = bin.charCodeAt(i), b = bin.charCodeAt(i + 1), c = bin.charCodeAt(i + 2);
      const n = (a << 16) | ((b || 0) << 8) | (c || 0);
      out += B64[(n >> 18) & 63] + B64[(n >> 12) & 63] + (i + 1 < bin.length ? B64[(n >> 6) & 63] : "=") + (i + 2 < bin.length ? B64[n & 63] : "=");
    }
    return out;
  }

  function preview(page, files, attachments, assetBase, originalHtml) {
    let html = files[page];
    if (typeof html !== "string") return "<p style='font:16px Georgia;padding:20px'>This page is removed in this change.</p>";
    if (typeof originalHtml === "string" && html !== originalHtml) {
      const a = originalHtml.replace(VERSION_RE, ""), b = html.replace(VERSION_RE, "");
      let i = 0;
      while (i < a.length && i < b.length && a[i] === b[i]) i++;
      const bodyAt = html.search(/<body[^>]*>/i);
      const at = html.lastIndexOf("<", Math.min(i + (html.length - b.length), html.length - 1));
      if (bodyAt !== -1 && at > bodyAt && html[at + 1] !== "/") html = html.slice(0, at) + '<i id="studio-change" style="display:block;height:0"></i>' + html.slice(at);
    }
    const css = files["style.css"], js = files["site.js"];
    if (typeof css === "string") html = html.replace(/<link\b[^>]*href=["']\/?style\.css[^"']*["'][^>]*>/i, () => `<style>${css.replace(/<\/style/gi, "<\\/style")}</style>`);
    if (typeof js === "string") html = html.replace(/<script\b([^>]*)src=["']\/?site\.js[^"']*["']([^>]*)><\/script>/i, (_, x, y) => `<script${x}src="data:text/javascript;base64,${toB64(js)}"${y}></script>`);
    for (const at of attachments || []) {
      const data = `data:${at.mime};base64,${at.base64}`;
      const name = at.name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      html = html.replace(new RegExp(`(["'(])\\/?${name}(?=["')?#])`, "g"), (_, p) => p + data);
    }
    const nav = `<script>document.addEventListener("click",function(e){var a=e.target.closest&&e.target.closest("a[href]");if(!a)return;var h=a.getAttribute("href");if(!h||h.charAt(0)==="#")return;e.preventDefault();var p=h.split("#")[0].split("?")[0].replace(/^https?:\\/\\/[^/]+/,"").replace(/^\\.?\\//,"");if(p===""||p==="/")p="index.html";if(/^[\\w.-]+\\.html?$/.test(p)&&window.webkit&&webkit.messageHandlers&&webkit.messageHandlers.nav)webkit.messageHandlers.nav.postMessage(p);},true);addEventListener("load",function(){var m=document.getElementById("studio-change");if(m){var el=m.nextElementSibling||m.parentElement;var r=(el||m).getBoundingClientRect();window.scrollTo(0,Math.max(0,r.top+window.scrollY-innerHeight/4));}});<\/script>`;
    const head = `<base href="${escAttr(assetBase)}">${nav}`;
    return /<head[^>]*>/i.test(html) ? html.replace(/<head[^>]*>/i, (m) => m + head) : head + html;
  }

  // ---------- Exact changes ----------

  function lineDiff(a, b) {
    const A = a.split("\n"), B = b.split("\n");
    let s = 0;
    while (s < A.length && s < B.length && A[s] === B[s]) s++;
    let ea = A.length, eb = B.length;
    while (ea > s && eb > s && A[ea - 1] === B[eb - 1]) { ea--; eb--; }
    const ops = [];
    for (const l of A.slice(Math.max(0, s - 2), s)) ops.push([" ", l]);
    // Small edits only touch a few lines; show removed then added lines.
    for (const l of A.slice(s, ea)) ops.push(["-", l]);
    for (const l of B.slice(s, eb)) ops.push(["+", l]);
    for (const l of A.slice(ea, ea + 2)) ops.push([" ", l]);
    return ops;
  }

  function diff(files, changes) {
    const out = [];
    const e = (s) => esc(s).replace(/"/g, "&quot;");
    for (const f of Object.keys(changes)) {
      const c = changes[f];
      out.push(`<h3>${e(f)}</h3>`);
      if (c.attachment) { out.push('<div class="gap">A file you attached</div>'); continue; }
      for (const [op, line] of lineDiff(files[f] || "", c.text)) out.push(`<div class="ln ${op === "+" ? "add" : op === "-" ? "del" : ""}">${e(line) || "&nbsp;"}</div>`);
    }
    return `<!DOCTYPE html><meta name="viewport" content="width=device-width,initial-scale=1"><style>body{margin:0;background:#f4efe9;color:#3b3029;font:12px/1.5 ui-monospace,Menlo,monospace}h3{font-size:13px;margin:12px}.ln{white-space:pre-wrap;word-break:break-word;padding:0 12px}.add{background:#dfe9d6;color:#24401f}.del{background:#f1d9d4;color:#6b2219;text-decoration:line-through}.gap{color:#5f5046;padding:2px 12px}</style>${out.join("")}`;
  }


  // ---------- Site check: a fixed list of house-rule and health checks ----------
  const MENU = ["Home", "About", "Performances", "Repertoire", "Recordings", "Media Kit", "Contact"];

  function check(files, paths, today) {
    const out = [];
    const all = new Set(paths && paths.length ? paths : Object.keys(files));
    const add = (level, area, message, page, extra) => out.push(Object.assign({ level, area, message, page: page || "", fix: "", safe: false, needsText: false }, extra || {}));
    const pages = Object.keys(files).filter((f) => /\.html?$/.test(f) && f.indexOf("/") < 0).sort();
    const label = (f) => pageLabel(f);

    // Domain and layout
    if (!all.has("CNAME") || !clean(files.CNAME || "")) add("problem", "Domain", "The CNAME file is missing or empty. It connects ryanzhupiano.com, so the site may not load at that address.");
    const nested = [...all].filter((p) => p.indexOf("/") >= 0 && !/^\.(github|claude)\//.test(p));
    if (nested.length) add("warning", "Files", `${nested.length} file${nested.length > 1 ? "s are" : " is"} inside folders (${nested.slice(0, 3).join(", ")}). The house rule is to keep everything in the top folder.`);

    // Menu, version labels, titles
    const versions = {};
    for (const f of pages) {
      const html = files[f];
      const nav = html.match(/<nav id="site-menu"[\s\S]*?<\/nav>/);
      if (!nav) add("problem", "Menu", "This page has no menu.", f);
      else {
        const items = [];
        const re = /<a [^>]*>([\s\S]*?)<\/a>/g; let m;
        while ((m = re.exec(nav[0]))) items.push(clean(stripTags(m[1])));
        if (items.join("|") !== MENU.join("|")) add("problem", "Menu", `The menu reads "${items.join(", ")}" instead of "${MENU.join(", ")}".`, f);
      }
      for (const asset of ["style.css", "site.js"]) {
        const m = html.match(new RegExp(asset.replace(".", "\\.") + "(\\?v=([\\w]+))?[\"']"));
        if (!m) add("warning", "Style", `This page doesn't load ${asset}.`, f);
        else if (!m[2]) add("warning", "Style", `This page loads ${asset} without a version label, so phones may show an old copy.`, f);
        else (versions[asset] = versions[asset] || {})[m[2]] = (versions[asset][m[2]] || []).concat(f);
      }
      if (!/<title>[^<]+<\/title>/.test(html)) add("warning", "Pages", "This page has no title (the name shown in browser tabs and Google).", f);
    }
    for (const asset of Object.keys(versions)) {
      const labels = Object.keys(versions[asset]);
      if (labels.length > 1) add("problem", "Style", `Pages load different versions of ${asset} (${labels.join(", ")}), so some pages may look out of date. They should all match.`, "", { fix: "versions", safe: true });
    }

    // Links, photos and files
    const missing = {};
    for (const f of pages) {
      const html = files[f];
      const re = /\s(href|src)="([^"]+)"/g; let m;
      while ((m = re.exec(html))) {
        let u = decode(m[2]).split("#")[0].split("?")[0];
        if (!u || /^(https?:|mailto:|tel:|data:|javascript:|\/\/)/i.test(u)) continue;
        u = u.replace(/^\.?\//, "");
        if (u === "") continue;
        if (!all.has(u)) (missing[f] = missing[f] || new Set()).add(u);
      }
      const imgs = html.match(/<img\b[^>]*>/g) || [];
      imgs.forEach((t, n) => {
        if (/\salt="/.test(t)) return;
        const src = (t.match(/\ssrc="([^"]*)"/) || [])[1] || "a photo";
        add("warning", "Photos", `The photo ${src} has no description for blind visitors. Type one to add it.`, f, { fix: `alt:${f}|${n}`, needsText: true });
      });
    }
    for (const f of Object.keys(missing)) add("problem", "Links", `Links or photos point to files that don't exist: ${[...missing[f]].slice(0, 5).join(", ")}.`, f);

    // Placeholders
    for (const f of pages) {
      const body = files[f].replace(/<script[\s\S]*?<\/script>|<style[\s\S]*?<\/style>/g, "");
      const text = stripTags(body);
      const ph = text.match(/\[[^\]\n]{2,80}\]/g);
      if (ph) add("warning", "Placeholders", `Still has placeholder text to fill in: ${[...new Set(ph)].slice(0, 4).join(", ")}.`, f);
    }

    // Contact form
    const contact = files["contact.html"];
    if (typeof contact === "string") {
      const form = contact.match(/<form[^>]*action="([^"]*)"/);
      if (!form) add("problem", "Booking form", "The Contact page has no booking form.", "contact.html");
      else if (!/formspree\.io\/f\/\w+/.test(form[1])) add("problem", "Booking form", `The booking form sends to "${form[1]}", not a Formspree address, so inquiries may not reach you.`, "contact.html");
      const unlabeled = [];
      const fre = /<(input|textarea|select)\b[^>]*>/g; let fm;
      while ((fm = fre.exec(contact))) {
        const t = fm[0];
        if (/type="(hidden|submit)"/.test(t) || /aria-label=/.test(t)) continue;
        const wrapped = contact.lastIndexOf("<label", fm.index) > contact.lastIndexOf("</label>", fm.index);
        const byFor = /id="([^"]+)"/.test(t) && contact.indexOf(`for="${t.match(/id="([^"]+)"/)[1]}"`) >= 0;
        if (!wrapped && !byFor) unlabeled.push(t);
      }
      if (unlabeled.length) add("warning", "Booking form", `${unlabeled.length} form field${unlabeled.length > 1 ? "s have" : " has"} no label for screen readers.`, "contact.html");
    }

    // Concert listings
    const perfs = readPerformances(files);
    if (files[PERF_PAGE] && !perfs) add("warning", "Concerts", "The Performances page isn't in the expected layout, so the concert checks were skipped.", PERF_PAGE);
    if (perfs) {
      const tk = todayKey(today);
      const html = files[PERF_PAGE];
      const finished = perfs.upcoming.filter((p) => { const d = parseDate(p.date); return d && d.key < tk; });
      if (finished.length) add("warning", "Concerts", `${finished.length} concert${finished.length > 1 ? "s have" : " has"} finished but ${finished.length > 1 ? "are" : "is"} still under Upcoming (${finished.map((p) => p.date + ", " + p.city).join("; ")}). Move ${finished.length > 1 ? "them" : "it"} to Past?`, PERF_PAGE, { fix: "movePast", safe: true });
      const seen = {};
      for (const p of perfs.upcoming.concat(perfs.past)) {
        const d = parseDate(p.date);
        if (!d) { add("warning", "Concerts", `A concert's date "${p.date}" couldn't be read.`, PERF_PAGE); continue; }
        const k = d.key + "|" + clean(p.city).toLowerCase();
        if (seen[k]) add("warning", "Concerts", `${p.date}, ${p.city} is listed twice.`, PERF_PAGE);
        seen[k] = true;
        for (const piece of p.programme) {
          if (/\bSonata\b/.test(piece) && /\bSonata (No\.|in [A-G])/.test(piece)) add("warning", "Concerts", `"${piece}" (${p.date}): sonatas are written "Composer: Sonata, Op. number", with no number or key.`, PERF_PAGE);
        }
      }
      for (const key of ["upcoming", "past"]) {
        const list = perfList(html, key + "-list");
        for (const it of list ? list.items : []) {
          const noEns = it.inner.replace(/<p class="ens">[\s\S]*?<\/p>/g, "");
          if (/<(em|i)\b/.test(noEns)) add("warning", "Concerts", `${stripTags(field(it.inner, /<p class="d">([\s\S]*?)<\/p>/))}: italics are only for the orchestra and conductor line.`, PERF_PAGE);
          if (key === "past" && /class="tix"/.test(it.inner)) add("warning", "Concerts", `${stripTags(field(it.inner, /<p class="d">([\s\S]*?)<\/p>/))} is in Past but still has a Tickets button.`, PERF_PAGE, { fix: "pastTickets", safe: true });
        }
      }
    }

    if (!out.some((x) => x.level === "problem")) add("ok", "Overall", out.length ? "No serious problems. A few small things are worth a look." : "Everything checked looks right.");
    return out;
  }


  // Mechanical fixes offered by the site check. Each returns a normal change (to preview and save).
  function fixSite(files, fixes, options) {
    options = options || {};
    const out = Object.assign({}, files);
    const done = [];
    const errors = [];
    for (const fx of fixes || []) {
      const id = typeof fx === "string" ? fx : fx.id;
      const text = typeof fx === "string" ? "" : clean(fx.text || "");
      if (id === "versions") {
        const pages = Object.keys(out).filter((f) => /\.html$/.test(f));
        const d = todayKey(options.today);
        const date = String(d).length === 8 ? String(d) : (options.today || "").replace(/-/g, "");
        const label = nextVersionLabel(pages.map((f) => out[f]), date);
        for (const f of pages) out[f] = out[f].replace(VERSION_RE, (_, pre) => pre + label);
        done.push("gives every page the same style version label");
      } else if (id === "movePast" || id === "pastTickets") {
        if (typeof out[PERF_PAGE] !== "string") continue;
        const lists = loadPerfsForEdit(Object.assign({}, files, { [PERF_PAGE]: out[PERF_PAGE] }));
        const all = lists.upcoming.concat(lists.past);
        const tk = todayKey(options.today);
        let n = 0;
        for (const p of all) {
          if (id === "movePast" && p.list === "upcoming" && (parseDate(p.date) || { key: Infinity }).key < tk) { p.list = "past"; delete p.raw; n++; }
          if (id === "pastTickets" && p.list === "past" && p.raw && /class="tix"/.test(p.raw)) { delete p.raw; n++; }
        }
        if (!n) continue;
        out[PERF_PAGE] = writePerformances(out[PERF_PAGE], all.filter((p) => p.list === "upcoming"), all.filter((p) => p.list === "past"));
        done.push(id === "movePast" ? `moves ${n} finished concert${n > 1 ? "s" : ""} to Past` : `removes ${n} Tickets button${n > 1 ? "s" : ""} from past concerts`);
      } else if (id.indexOf("alt:") === 0) {
        const [page, nStr] = id.slice(4).split("|");
        if (!text) { errors.push("Please type a description of the photo."); continue; }
        const html = out[page];
        if (typeof html !== "string") continue;
        let i = -1;
        out[page] = html.replace(/<img\b[^>]*>/g, (tag) => {
          i++;
          if (String(i) !== nStr || /\salt="/.test(tag)) return tag;
          return tag.replace(/^<img\b/, `<img alt="${escAttr(text)}"`);
        });
        done.push(`adds a photo description on ${pageLabel(page)}`);
      }
    }
    if (!done.length && !errors.length) errors.push("Nothing needed fixing.");
    const summary = done.length ? "Site check: " + done.join("; ") + "." : "";
    return finish(files, out, {}, summary, errors, [], done.length && out[PERF_PAGE] !== files[PERF_PAGE] ? PERF_PAGE : null);
  }

  // Outside links on the site, for the app to test (it never submits the form).
  function outsideLinks(files) {
    const seen = {};
    const own = clean((files.CNAME || "").split("\n")[0]).toLowerCase();
    for (const f of Object.keys(files).filter((x) => /\.html?$/.test(x))) {
      const html = files[f].replace(/<script[\s\S]*?<\/script>/g, "");
      const re = /\s(href|src|action)="(https?:\/\/[^"]+)"/g; let m;
      while ((m = re.exec(html))) {
        const u = decode(m[2]);
        if (/fonts\.(googleapis|gstatic)\.com/.test(u)) continue;
        if (own && u.toLowerCase().indexOf("//" + own) >= 0) continue; // the site's own pages are checked as files
        (seen[u] = seen[u] || []).indexOf(f) < 0 && seen[u].push(f);
      }
    }
    return Object.keys(seen).sort().map((url) => {
      const yt = url.match(/youtube(?:-nocookie)?\.com\/embed\/([\w-]+)/);
      return { url, pages: seen[url], youtubeId: yt ? yt[1] : "", form: /formspree\.io\/f\//.test(url) };
    });
  }

  root.SiteEngine = {
    version: "1.0",
    summarize,
    brief: briefFor,
    apply,
    preview,
    diff,
    actionKinds: ACTION_KINDS,
    parseDate: (s) => { const p = parseDate(s); return p ? isoDate(p) : ""; },
    youtubeId,
    nextVersionLabel,
    check,
    fix: fixSite,
    outsideLinks,
  };
})(typeof globalThis !== "undefined" ? globalThis : this);
