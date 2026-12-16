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

  root.MediaKit = { kitBios, relabelKit, PAGE, readBio, updateBio, countWords, bioHtml, unzip: (b64) => unzip(b64ToBytes(b64)).map((f) => f.name), b64ToBytes, bytesToB64, utf8Decode };
})(typeof globalThis !== "undefined" ? globalThis : this);
