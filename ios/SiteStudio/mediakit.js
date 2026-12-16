// Media Kit files: reads and writes Word (.docx) files and builds the matching PDF layout.
// Plain JavaScript with no outside libraries, so it runs inside the app (JavaScriptCore)
// and in the tests (Node). Word files are ZIP archives of XML, so this includes a small
// ZIP reader (with a DEFLATE decoder) and a ZIP writer.
(function (root) {
  "use strict";

  // ---------- Base64 ----------
  const B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  const B64REV = (() => { const t = new Int16Array(256).fill(-1); for (let i = 0; i < 64; i++) t[B64.charCodeAt(i)] = i; return t; })();
  function b64ToBytes(s) {
    s = String(s).replace(/[^A-Za-z0-9+/]/g, "");
    const out = new Uint8Array(Math.floor((s.length * 3) / 4));
    let o = 0, buf = 0, bits = 0;
    for (let i = 0; i < s.length; i++) {
      buf = (buf << 6) | B64REV[s.charCodeAt(i)]; bits += 6;
      if (bits >= 8) { bits -= 8; out[o++] = (buf >> bits) & 255; }
    }
    return out.subarray(0, o);
  }
  function bytesToB64(b) {
    let s = "";
    for (let i = 0; i < b.length; i += 3) {
      const n = (b[i] << 16) | ((b[i + 1] || 0) << 8) | (b[i + 2] || 0);
      s += B64[(n >> 18) & 63] + B64[(n >> 12) & 63] + (i + 1 < b.length ? B64[(n >> 6) & 63] : "=") + (i + 2 < b.length ? B64[n & 63] : "=");
    }
    return s;
  }

  // ---------- UTF-8 ----------
  function utf8Encode(str) {
    const out = [];
    for (let i = 0; i < str.length; i++) {
      let c = str.charCodeAt(i);
      if (c >= 0xd800 && c < 0xdc00 && i + 1 < str.length) { c = 0x10000 + ((c - 0xd800) << 10) + (str.charCodeAt(++i) - 0xdc00); }
      if (c < 0x80) out.push(c);
      else if (c < 0x800) out.push(0xc0 | (c >> 6), 0x80 | (c & 63));
      else if (c < 0x10000) out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
      else out.push(0xf0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
    }
    return Uint8Array.from(out);
  }
  function utf8Decode(b) {
    let s = "";
    for (let i = 0; i < b.length;) {
      const c = b[i++];
      let cp;
      if (c < 0x80) cp = c;
      else if (c < 0xe0) cp = ((c & 31) << 6) | (b[i++] & 63);
      else if (c < 0xf0) cp = ((c & 15) << 12) | ((b[i++] & 63) << 6) | (b[i++] & 63);
      else cp = ((c & 7) << 18) | ((b[i++] & 63) << 12) | ((b[i++] & 63) << 6) | (b[i++] & 63);
      if (cp > 0xffff) { cp -= 0x10000; s += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 1023)); }
      else s += String.fromCharCode(cp);
    }
    return s;
  }

  // ---------- DEFLATE decoder (RFC 1951) ----------
  const LBASE = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258];
  const LEXTRA = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
  const DBASE = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577];
  const DEXTRA = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13];
  const CLORDER = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];

  function huffman(lengths) {
    const counts = new Uint16Array(16), offs = new Uint16Array(16);
    for (const l of lengths) counts[l]++;
    counts[0] = 0;
    for (let i = 1; i < 16; i++) offs[i] = offs[i - 1] + counts[i - 1];
    const symbols = new Uint16Array(lengths.length);
    for (let s = 0; s < lengths.length; s++) if (lengths[s]) symbols[offs[lengths[s]]++] = s;
    return { counts, symbols };
  }

  function inflateRaw(src) {
    let pos = 0, bitBuf = 0, bitCnt = 0;
    let out = new Uint8Array(Math.max(1024, src.length * 4)), len = 0;
    const need = (n) => { if (len + n > out.length) { const b = new Uint8Array(Math.max(out.length * 2, len + n)); b.set(out.subarray(0, len)); out = b; } };
    const bits = (n) => {
      while (bitCnt < n) { if (pos >= src.length) throw new Error("Word file is cut short."); bitBuf |= src[pos++] << bitCnt; bitCnt += 8; }
      const v = bitBuf & ((1 << n) - 1); bitBuf >>>= n; bitCnt -= n; return v;
    };
    const decode = (h) => {
      let code = 0, first = 0, index = 0;
      for (let l = 1; l < 16; l++) {
        code |= bits(1);
        const count = h.counts[l];
        if (code - count < first) return h.symbols[index + (code - first)];
        index += count; first += count; first <<= 1; code <<= 1;
      }
      throw new Error("Word file is damaged.");
    };
    const fixedL = (() => { const l = new Array(288); for (let i = 0; i < 144; i++) l[i] = 8; for (let i = 144; i < 256; i++) l[i] = 9; for (let i = 256; i < 280; i++) l[i] = 7; for (let i = 280; i < 288; i++) l[i] = 8; return huffman(l); })();
    const fixedD = huffman(new Array(30).fill(5));
    let final = 0;
    while (!final) {
      final = bits(1);
      const type = bits(2);
      if (type === 0) {
        bitBuf = 0; bitCnt = 0;
        const n = src[pos] | (src[pos + 1] << 8); pos += 4;
        need(n); out.set(src.subarray(pos, pos + n), len); len += n; pos += n;
        continue;
      }
      let lit = fixedL, dist = fixedD;
      if (type === 2) {
        const hlit = bits(5) + 257, hdist = bits(5) + 1, hclen = bits(4) + 4;
        const cl = new Array(19).fill(0);
        for (let i = 0; i < hclen; i++) cl[CLORDER[i]] = bits(3);
        const clh = huffman(cl);
        const lens = [];
        while (lens.length < hlit + hdist) {
          const sym = decode(clh);
          if (sym < 16) lens.push(sym);
          else if (sym === 16) { const p = lens[lens.length - 1]; for (let r = 3 + bits(2); r > 0; r--) lens.push(p); }
          else if (sym === 17) { for (let r = 3 + bits(3); r > 0; r--) lens.push(0); }
          else { for (let r = 11 + bits(7); r > 0; r--) lens.push(0); }
        }
        lit = huffman(lens.slice(0, hlit)); dist = huffman(lens.slice(hlit));
      } else if (type !== 1) throw new Error("Word file is damaged.");
      for (;;) {
        const sym = decode(lit);
        if (sym < 256) { need(1); out[len++] = sym; }
        else if (sym === 256) break;
        else {
          const li = sym - 257;
          const n = LBASE[li] + bits(LEXTRA[li]);
          const di = decode(dist);
          const d = DBASE[di] + bits(DEXTRA[di]);
          need(n);
          for (let k = 0; k < n; k++) { out[len] = out[len - d]; len++; }
        }
      }
    }
    return out.subarray(0, len);
  }

  // ---------- ZIP ----------
  const CRC = (() => { const t = new Uint32Array(256); for (let n = 0; n < 256; n++) { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; t[n] = c >>> 0; } return t; })();
  function crc32(b) { let c = 0xffffffff; for (let i = 0; i < b.length; i++) c = CRC[(c ^ b[i]) & 255] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; }
  const u16 = (b, i) => b[i] | (b[i + 1] << 8);
  const u32 = (b, i) => (b[i] | (b[i + 1] << 8) | (b[i + 2] << 16) | (b[i + 3] << 24)) >>> 0;

  function unzip(bytes) {
    let eocd = -1;
    for (let i = bytes.length - 22; i >= Math.max(0, bytes.length - 65557); i--) if (u32(bytes, i) === 0x06054b50) { eocd = i; break; }
    if (eocd < 0) throw new Error("That isn't a Word file.");
    const count = u16(bytes, eocd + 10);
    let p = u32(bytes, eocd + 16);
    const files = [];
    for (let k = 0; k < count; k++) {
      if (u32(bytes, p) !== 0x02014b50) throw new Error("Word file is damaged.");
      const method = u16(bytes, p + 10), csize = u32(bytes, p + 20), nlen = u16(bytes, p + 28), xlen = u16(bytes, p + 30), clen = u16(bytes, p + 32), off = u32(bytes, p + 42);
      const name = utf8Decode(bytes.subarray(p + 46, p + 46 + nlen));
      const lnlen = u16(bytes, off + 26), lxlen = u16(bytes, off + 28);
      const data = bytes.subarray(off + 30 + lnlen + lxlen, off + 30 + lnlen + lxlen + csize);
      files.push({ name, data: method === 0 ? data : method === 8 ? inflateRaw(data) : (() => { throw new Error("Word file uses an unknown packing."); })() });
      p += 46 + nlen + xlen + clen;
    }
    return files;
  }

  // Writes the files uncompressed ("stored"), which Word and Pages read without trouble.
  function zip(files) {
    const parts = [], central = [];
    let offset = 0;
    const le = (n, size) => { const a = []; for (let i = 0; i < size; i++) a.push((n >>> (8 * i)) & 255); return a; };
    for (const f of files) {
      const name = utf8Encode(f.name), data = f.data, crc = crc32(data);
      const head = [].concat(le(0x04034b50, 4), le(20, 2), le(0x0800, 2), le(0, 2), le(0, 2), le(0x21, 2), le(crc, 4), le(data.length, 4), le(data.length, 4), le(name.length, 2), le(0, 2));
      parts.push(Uint8Array.from(head), name, data);
      central.push(Uint8Array.from([].concat(le(0x02014b50, 4), le(20, 2), le(20, 2), le(0x0800, 2), le(0, 2), le(0, 2), le(0x21, 2), le(crc, 4), le(data.length, 4), le(data.length, 4), le(name.length, 2), le(0, 2), le(0, 2), le(0, 2), le(0, 2), le(0, 4), le(offset, 4))), name);
      offset += head.length + name.length + data.length;
    }
    const csize = central.reduce((s, b) => s + b.length, 0);
    const end = Uint8Array.from([].concat(le(0x06054b50, 4), le(0, 2), le(0, 2), le(files.length, 2), le(files.length, 2), le(csize, 4), le(offset, 4), le(0, 2)));
    const all = parts.concat(central, [end]);
    const out = new Uint8Array(all.reduce((s, b) => s + b.length, 0));
    let o = 0; for (const b of all) { out.set(b, o); o += b.length; }
    return out;
  }

  // ---------- Word documents ----------
  const xmlEsc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  const xmlText = (s) => s.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, "&");

  function paragraphsOf(xml) {
    const out = [];
    const re = /<w:p\b[^>]*>([\s\S]*?)<\/w:p>/g; let m;
    while ((m = re.exec(xml))) {
      const style = (m[1].match(/<w:pStyle w:val="([^"]+)"/) || [])[1] || "";
      let text = "";
      const tr = /<w:t(?:\s[^>]*)?>([\s\S]*?)<\/w:t>|<w:tab\/>|<w:br\/>/g; let t;
      while ((t = tr.exec(m[1]))) text += t[1] !== undefined ? xmlText(t[1]) : t[0] === "<w:tab/>" ? "\t" : "\n";
      out.push({ style, text, xml: m[0] });
    }
    return out;
  }

  // The heading paragraph: styled Title or Heading 1, otherwise none.
  const titleOf = (paras) => paras.find((p) => /^(Title|Heading1|heading 1)$/i.test(p.style) && p.text.trim());

  /// A biography's title and paragraphs, from its Word file.
  function readBio(docxB64) {
    const files = unzip(b64ToBytes(docxB64));
    const doc = files.find((f) => f.name === "word/document.xml");
    if (!doc) throw new Error("That Word file has no text.");
    const paras = paragraphsOf(utf8Decode(doc.data));
    const title = titleOf(paras);
    return { title: title ? title.text : "", paragraphs: paras.filter((p) => p !== title && p.text.trim()).map((p) => p.text.trim()) };
  }

  // Counted the way Word counts: every group of characters between spaces.
  const countWords = (paras) => paras.join(" ").split(/\s+/).filter(Boolean).length;

  /// Writes the new paragraphs into a copy of the original Word file, keeping its styles and layout.
  function writeBio(docxB64, title, paragraphs) {
    const files = unzip(b64ToBytes(docxB64));
    const doc = files.find((f) => f.name === "word/document.xml");
    const xml = utf8Decode(doc.data);
    const bodyStart = xml.indexOf("<w:body>") + "<w:body>".length;
    const sect = xml.search(/<w:sectPr[\s>]/);
    const bodyEnd = sect >= 0 ? sect : xml.indexOf("</w:body>");
    const paras = paragraphsOf(xml.slice(bodyStart, bodyEnd));
    const head = titleOf(paras);
    const titleXml = head ? head.xml : "";
    // Body paragraphs reuse the spacing of the first original body paragraph.
    const first = paras.find((p) => p !== head && p.text.trim());
    const pPr = first ? (first.xml.match(/<w:pPr>[\s\S]*?<\/w:pPr>/) || [""])[0] : "";
    const newTitle = titleXml.replace(/(<w:t(?:\s[^>]*)?>)[\s\S]*?(<\/w:t>)/, (_, a, b) => a + xmlEsc(title) + b).replace(/(<\/w:t>)[\s\S]*?(<\/w:p>)$/, "$1</w:r>$2");
    const body = paragraphs.map((t) => `<w:p>${pPr}<w:r><w:t xml:space="preserve">${xmlEsc(t)}</w:t></w:r></w:p>`).join("");
    doc.data = utf8Encode(xml.slice(0, bodyStart) + newTitle + body + xml.slice(bodyEnd));
    const core = files.find((f) => f.name === "docProps/core.xml");
    if (core) core.data = utf8Encode(utf8Decode(core.data).replace(/(<dc:title>)[\s\S]*?(<\/dc:title>)/, (_, a, b) => a + xmlEsc(title) + b));
    return bytesToB64(zip(files));
  }

  // ---------- PDF layouts (the app turns this HTML into a PDF) ----------
  const htmlEsc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

  // Measured from the current bio PDFs: Times, title 24/28pt, body 12/18.5pt,
  // a 0.6pt rule in #6A5B50 under the title, text in #3B3029, US Letter with
  // 88.8pt side margins. The app prints this HTML with those page margins.
  const PAGE = { width: 612, height: 792, top: 85, bottom: 72, left: 88.8, right: 88.8 };

  function bioHtml(title, paragraphs) {
    return `<!DOCTYPE html><html><head><meta charset="utf-8"><title>${htmlEsc(title)}</title><style>
      body{font-family:"Times New Roman",Times,serif;color:#3B3029;margin:0}
      h1{font-weight:normal;font-size:24pt;line-height:28pt;margin:0 0 14pt;padding-bottom:7.2pt;border-bottom:0.6pt solid #6A5B50}
      p{font-size:12pt;line-height:18.5pt;margin:0 0 10pt}
    </style></head><body><h1>${htmlEsc(title)}</h1>${paragraphs.map((p) => `<p>${htmlEsc(p)}</p>`).join("")}</body></html>`;
  }

  /// Everything needed to update one biography: new Word file, PDF layout and the new title.
  function updateBio(docxB64, paragraphs) {
    const old = readBio(docxB64);
    const clean = paragraphs.map((p) => String(p).replace(/\s+/g, " ").trim()).filter(Boolean);
    if (!clean.length) throw new Error("The biography is empty.");
    const words = countWords(clean);
    const title = /\(\d+ words\)/.test(old.title) ? old.title.replace(/\(\d+ words\)/, `(${words} words)`) : old.title || "Ryan Zhu, Piano";
    return { title, words, oldWords: countWords(old.paragraphs), docx: writeBio(docxB64, title, clean), pdfHtml: bioHtml(title, clean) };
  }

  // ---------- The Media Kit page ----------
  const plain = (h) => xmlText(h.replace(/<[^>]+>/g, "")).replace(/\s+/g, " ").trim();

  /// Each biography on media-kit.html that has both a Word file and a PDF.
  function kitBios(html) {
    const out = [];
    const re = /<li\b[^>]*>([\s\S]*?)<\/li>/g; let m;
    while ((m = re.exec(html || ""))) {
      const docx = (m[1].match(/href="([^"\/]+\.docx)"/) || [])[1];
      const pdf = (m[1].match(/href="([^"\/]+\.pdf)"/) || [])[1];
      const label = plain((m[1].match(/<span>([\s\S]*?)<\/span>/) || [])[1] || "");
      if (docx && pdf && /bio/i.test(docx + " " + label)) out.push({ label, docx, pdf });
    }
    return out;
  }

  /// The repertoire list's Word file and PDF on media-kit.html, or null.
  function kitRepertoire(html) {
    const re = /<li\b[^>]*>([\s\S]*?)<\/li>/g; let m;
    while ((m = re.exec(html || ""))) {
      const docx = (m[1].match(/href="([^"\/]+\.docx)"/) || [])[1];
      const pdf = (m[1].match(/href="([^"\/]+\.pdf)"/) || [])[1];
      const label = plain((m[1].match(/<span>([\s\S]*?)<\/span>/) || [])[1] || "");
      if (docx && pdf && /repertoire/i.test(docx + " " + label)) return { label, docx, pdf };
    }
    return null;
  }

  /// media-kit.html with the "(N words)" in that biography's label changed to the new count.
  function relabelKit(html, docx, words) {
    let found = false;
    const next = html.replace(/<li\b[^>]*>[\s\S]*?<\/li>/g, (li) => {
      if (found || li.indexOf(`href="${docx}"`) < 0) return li;
      found = true;
      return li.replace(/(<span>[\s\S]*?)\(\d+ words\)/, `$1(${words} words)`);
    });
    return next;
  }

  // ---------- Repertoire list ----------
  const decode = (h) => xmlText(h.replace(/<[^>]+>/g, "").replace(/&nbsp;/g, " ").replace(/&#(\d+);/g, (_, n) => String.fromCharCode(+n))).replace(/\s+/g, " ").trim();

  /// The Repertoire page as sections → composers → works → sub-items.
  function parseRepertoire(html) {
    const sections = [];
    const secRe = /<div class="rep-sec">\s*<h2[^>]*>([\s\S]*?)<\/h2>([\s\S]*?)(?=<div class="rep-sec">|<\/main>|$)/g; let sm;
    while ((sm = secRe.exec(html || ""))) {
      const section = { name: decode(sm[1]), composers: [] };
      const compRe = /<div class="comp">\s*<h3[^>]*>([\s\S]*?)<\/h3>\s*<ul>([\s\S]*?)<\/ul>\s*<\/div>/g; let cm;
      while ((cm = compRe.exec(sm[2]))) section.composers.push({ name: decode(cm[1]), works: parseWorks(cm[2]) });
      if (section.composers.length) sections.push(section);
    }
    return sections;
  }

  // Top-level <li> items, each with its own nested <li> items.
  function parseWorks(ul) {
    const works = []; const tag = /<(\/?)(ul|li)\b([^>]*)>/g; let m, depth = 0, cur = null, sub = null, last = 0;
    const text = (t) => { if (sub) sub.text += t; else if (cur && depth === 0) cur.title += t; };
    while ((m = tag.exec(ul))) {
      text(ul.slice(last, m.index)); last = tag.lastIndex;
      const closing = m[1] === "/", name = m[2];
      if (name === "ul") { depth += closing ? -1 : 1; continue; }
      if (!closing && depth === 0) { cur = { title: "", subs: [] }; works.push(cur); }
      else if (!closing && depth === 1 && cur) { sub = { text: "", book: /class="[^"]*\bbk\b/.test(m[3]) }; cur.subs.push(sub); }
      else if (closing && sub) sub = null;
    }
    for (const w of works) { w.title = decode(w.title); w.subs.forEach((x) => (x.text = decode(x.text))); w.subs = w.subs.filter((x) => x.text); }
    return works.filter((w) => w.title);
  }

  // A "Book I" line is a bold heading only when other lines sit under it.
  const boldBook = (work, sub) => sub.book && work.subs.some((x) => !x.book);

  /// Rebuilds the Repertoire List Word file from the Repertoire page, reusing
  /// the existing file's own paragraph formats for each kind of line.
  function repertoireDocx(docxB64, sections) {
    const files = unzip(b64ToBytes(docxB64));
    const doc = files.find((f) => f.name === "word/document.xml");
    if (!doc) throw new Error("That Word file has no text.");
    const xml = utf8Decode(doc.data);
    const bodyStart = xml.indexOf("<w:body>") + "<w:body>".length;
    const sect = xml.search(/<w:sectPr[\s>]/);
    const bodyEnd = sect >= 0 ? sect : xml.indexOf("</w:body>");
    const paras = paragraphsOf(xml.slice(bodyStart, bodyEnd));
    const pPr = (p) => (p.xml.match(/<w:pPr>[\s\S]*?<\/w:pPr>/) || [""])[0];
    const isSection = (p) => /<w:spacing w:val="\d+"\/>/.test(p.xml) && /<w:b\/>/.test(p.xml);
    const isComposer = (p) => /<w:pBdr><w:top/.test(p.xml);
    const indented = (p) => /<w:ind w:left/.test(p.xml);
    const keep = (p) => /<w:keepNext\/>/.test(pPr(p));
    const find = (test, what) => { const p = paras.find(test); if (!p) throw new Error(`The Repertoire List Word file has changed shape (no ${what} line found), so it can't be rebuilt automatically.`); return p.xml; };
    const firstComposerIndex = paras.findIndex(isComposer);
    const T = {
      head: paras.slice(0, paras.findIndex(isSection)).map((p) => p.xml).join(""),
      section: find((p) => isSection(p) && !/pageBreakBefore/.test(p.xml), "section heading"),
      sectionNewPage: paras.some((p) => isSection(p) && /pageBreakBefore/.test(p.xml)) ? find((p) => isSection(p) && /pageBreakBefore/.test(p.xml), "section heading") : null,
      composerFirst: find(isComposer, "composer"),
      composer: (paras.slice(firstComposerIndex + 1).find((p) => isComposer(p) && p.xml !== paras[firstComposerIndex].xml.replace(/>[^<]*<\/w:t>/, "")) || paras[firstComposerIndex]).xml,
      workParent: find((p) => !isSection(p) && !isComposer(p) && !indented(p) && keep(p) && paras.indexOf(p) > 1, "work with movements"),
      work: find((p) => !isSection(p) && !isComposer(p) && !indented(p) && !keep(p) && paras.indexOf(p) > 1, "work"),
      book: find((p) => indented(p) && /<w:b\/>/.test(p.xml), "book heading"),
      sub: find((p) => indented(p) && !/<w:b\/>/.test(p.xml), "movement"),
    };
    // The second and later composers in a section have a little more space above.
    const firstSpacing = (T.composerFirst.match(/w:before="(\d+)"/) || [])[1];
    const later = paras.filter(isComposer).map((p) => p.xml).find((x) => (x.match(/w:before="(\d+)"/) || [])[1] !== firstSpacing);
    if (later) T.composer = later;
    const fill = (tpl, text) => tpl.replace(/(<w:t(?:\s[^>]*)?>)[\s\S]*?(<\/w:t>)/, (_, a, b) => a + xmlEsc(text) + b);
    let body = T.head;
    sections.forEach((s, si) => {
      body += fill(si && T.sectionNewPage ? T.sectionNewPage : T.section, `${s.name.toUpperCase()} REPERTOIRE`);
      s.composers.forEach((c, ci) => {
        body += fill(ci ? T.composer : T.composerFirst, c.name);
        for (const w of c.works) {
          body += fill(w.subs.length ? T.workParent : T.work, w.title);
          for (const x of w.subs) body += fill(boldBook(w, x) ? T.book : T.sub, x.text);
        }
      });
    });
    doc.data = utf8Encode(xml.slice(0, bodyStart) + body + xml.slice(bodyEnd));
    return bytesToB64(zip(files));
  }

  // Measured from the current Repertoire List: 1in margins (0.9in at the bottom),
  // Cambria (shown as Caladea) for headings, Libre Baskerville for works.
  const REP_PAGE = { width: 612, height: 792, top: 72, bottom: 64.8, left: 72, right: 72 };

  /// The PDF layout of the repertoire list. Font files are loaded from the app.
  function repertoireHtml(sections, title, subtitle) {
    const face = (family, file, style, weight) => `@font-face{font-family:"${family}";src:url("${file}");font-style:${style};font-weight:${weight}}`;
    const css = [
      face("Caladea", "Caladea-Regular.ttf", "normal", 400), face("Caladea", "Caladea-Bold.ttf", "normal", 700),
      face("Caladea", "Caladea-Italic.ttf", "italic", 400), face("Libre Baskerville", "LibreBaskerville-Regular.ttf", "normal", 400),
      face("Libre Baskerville", "LibreBaskerville-Bold.ttf", "normal", 700),
      `body{margin:0;color:#000;font-family:"Libre Baskerville",serif}`,
      `p{margin:0;orphans:2;widows:2}`,
      `.t{font-family:Caladea,serif;font-size:26pt;line-height:32pt;color:#3B3029}`,
      `.st{font-size:10pt;line-height:14pt;padding-bottom:10pt;border-bottom:0.75pt solid #B9A692}`,
      `.sec{font-family:Caladea,serif;font-weight:700;font-size:14pt;line-height:18pt;letter-spacing:1.4pt;margin-top:18pt}`,
      `.sec.np{break-before:page;page-break-before:always;margin-top:0}`,
      `.c{font-family:Caladea,serif;font-style:italic;font-size:12pt;line-height:16pt;margin-top:16pt;padding-top:8pt;border-top:0.5pt solid #BFB6AE;margin-bottom:1pt}`,
      `.c.f{margin-top:14pt}`,
      `.w{font-size:10pt;line-height:17.5pt}`,
      `.s{font-size:9.5pt;line-height:15.75pt;padding-left:28pt}`,
      `.b{font-weight:700}`,
      `.keep{break-inside:avoid;page-break-inside:avoid}`,
    ].join("\n");
    // Lines Word keeps with the next one are grouped so a page never breaks between them.
    let out = `<p class="t">${htmlEsc(title || "Repertoire List")}</p><p class="st">${htmlEsc(subtitle || "Ryan Zhu")}</p>`;
    sections.forEach((s, si) => {
      const lines = [];
      s.composers.forEach((c, ci) => {
        lines.push({ html: `<p class="c${ci ? "" : " f"}">${htmlEsc(c.name)}</p>`, keep: true });
        for (const w of c.works) {
          lines.push({ html: `<p class="w">${htmlEsc(w.title)}</p>`, keep: w.subs.length > 0 });
          for (const x of w.subs) lines.push({ html: `<p class="s${boldBook(w, x) ? " b" : ""}">${htmlEsc(x.text)}</p>`, keep: boldBook(w, x) });
        }
      });
      let group = `<p class="sec${si ? " np" : ""}">${htmlEsc(s.name.toUpperCase())} REPERTOIRE</p>`, open = true;
      for (const l of lines) {
        if (open) { group += l.html; if (!l.keep) { out += `<div class="keep">${group}</div>`; group = ""; open = false; } }
        else if (l.keep) { group = l.html; open = true; }
        else out += l.html;
      }
      if (group) out += `<div class="keep">${group}</div>`;
    });
    return `<!DOCTYPE html><html><head><meta charset="utf-8"><title>${htmlEsc(title || "Repertoire List")}</title><style>${css}</style></head><body>${out}</body></html>`;
  }

  /// The Repertoire page with its lists rewritten from the given sections, in the page's own markup.
  function writeRepertoirePage(html, sections) {
    const first = html.indexOf('<div class="rep-sec">');
    if (first < 0) throw new Error("The Repertoire page has no repertoire lists to update.");
    const closeRe = /<\/div>\s*<\/section>|<\/main>/g; closeRe.lastIndex = first;
    const close = closeRe.exec(html);
    const end = close ? close.index : html.length;
    const e = (t) => htmlEsc(String(t).replace(/\s+/g, " ").trim()).replace(/&quot;/g, '"');
    const lines = sections.filter((s) => s.name && s.composers.length).map((s) =>
      `<div class="rep-sec"><h2>${e(s.name)}</h2><div class="comps">` +
      s.composers.filter((c) => c.name && c.works.length).map((c) => `<div class="comp"><h3>${e(c.name)}</h3><ul>` +
        c.works.filter((w) => String(w.title).trim()).map((w) => {
          const subs = (w.subs || []).filter((x) => String(x.text).trim());
          return `<li>${e(w.title)}` + (subs.length ? `<ul>${subs.map((x) => `<li${x.book ? ' class="bk"' : ""}>${e(x.text)}</li>`).join("")}</ul>` : "") + "</li>";
        }).join("") + "</ul></div>").join("") + "</div></div>");
    if (!lines.length) throw new Error("The repertoire would be empty.");
    return html.slice(0, first) + lines.join("\n") + "\n" + html.slice(end);
  }

  /// Sorts by surname, as the Solo Piano list is.
  const surname = (name) => { const p = String(name).trim().split(/\s+/); return (p[p.length - 1] || "").normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase(); };
  function isSortedBySurname(composers) {
    for (let i = 1; i < composers.length; i++) if (surname(composers[i - 1].name) > surname(composers[i].name)) return false;
    return true;
  }

  /// The Word file and PDF layout for the repertoire list, from the Repertoire page.
  function updateRepertoire(docxB64, repertoireHtmlPage) {
    const sections = parseRepertoire(repertoireHtmlPage);
    if (!sections.length) throw new Error("No repertoire was found on the Repertoire page.");
    const files = unzip(b64ToBytes(docxB64));
    const paras = paragraphsOf(utf8Decode(files.find((f) => f.name === "word/document.xml").data));
    const head = paras.filter((p) => p.text.trim()).slice(0, 2).map((p) => p.text.trim());
    const works = sections.reduce((n, s) => n + s.composers.reduce((m, c) => m + c.works.length, 0), 0);
    return { sections: sections.length, composers: sections.reduce((n, s) => n + s.composers.length, 0), works,
      docx: repertoireDocx(docxB64, sections), pdfHtml: repertoireHtml(sections, head[0], head[1]) };
  }

  root.MediaKit = { REP_PAGE, kitRepertoire, writeRepertoirePage, isSortedBySurname, surname, parseRepertoire, repertoireHtml, updateRepertoire, kitBios, relabelKit, PAGE, readBio, updateBio, countWords, bioHtml, unzip: (b64) => unzip(b64ToBytes(b64)).map((f) => f.name), b64ToBytes, bytesToB64, utf8Decode };
})(typeof globalThis !== "undefined" ? globalThis : this);
