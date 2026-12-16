// Tests for mediakit.js against real media-kit Word files (copied into fixtures).
const fs = require("fs"); const vm = require("vm"); const zlib = require("zlib");
const ctx = {}; vm.createContext(ctx);
vm.runInContext(fs.readFileSync(__dirname + "/../SiteStudio/mediakit.js", "utf8"), ctx);
const MK = ctx.MediaKit; const dir = __dirname + "/fixtures";
let ok = 0, bad = 0; const check = (name, cond, extra) => { if (cond) ok++; else { bad++; console.log("FAIL", name, extra === undefined ? "" : extra); } };

// Unzips with Node's own zlib to prove the app's ZIP writer makes a normal file.
function nodeUnzip(buf) {
  const out = {}; let i = 0;
  while (buf.readUInt32LE(i) === 0x04034b50) {
    const method = buf.readUInt16LE(i + 8), size = buf.readUInt32LE(i + 18), nlen = buf.readUInt16LE(i + 26), xlen = buf.readUInt16LE(i + 28);
    const name = buf.slice(i + 30, i + 30 + nlen).toString(); const start = i + 30 + nlen + xlen;
    const raw = buf.slice(start, start + size); out[name] = method === 8 ? zlib.inflateRawSync(raw) : raw; i = start + size;
  }
  return out;
}

const html = fs.readFileSync(dir + "/media-kit.html", "utf8");
const bios = MK.kitBios(html);
check("finds three bios", bios.length === 3, bios.map((b) => b.docx));
check("bio pdf names", bios.every((b) => b.pdf === b.docx.replace(/docx$/, "pdf")));

for (const [n, file, style] of [[109, "Ryan-Zhu-Bio-109-words.docx", "Title"], [441, "Ryan-Zhu-Bio-441-words.docx", "Heading 1"]]) {
  const b64 = fs.readFileSync(dir + "/" + file).toString("base64");
  const bio = MK.readBio(b64);
  check(`${n} title (${style})`, bio.title === `Ryan Zhu, Piano (${n} words)`, bio.title);
  check(`${n} word count matches its label`, MK.countWords(bio.paragraphs) === n, MK.countWords(bio.paragraphs));
  const same = MK.updateBio(b64, bio.paragraphs);
  check(`${n} unchanged text keeps title`, same.title === bio.title, same.title);
  const edited = bio.paragraphs.slice(); edited[0] = edited[0] + " Extra <three> words & more.";
  const u = MK.updateBio(b64, edited);
  check(`${n} new count`, u.words === n + 5 && u.title === `Ryan Zhu, Piano (${n + 5} words)`, u.title);
  const back = MK.readBio(u.docx);
  check(`${n} round trip`, JSON.stringify(back.paragraphs) === JSON.stringify(edited) && back.title === u.title, back.paragraphs[0]);
  const parts = nodeUnzip(Buffer.from(u.docx, "base64"));
  const orig = nodeUnzip(fs.readFileSync(dir + "/" + file));
  check(`${n} same parts`, Object.keys(parts).sort().join() === Object.keys(orig).sort().join());
  check(`${n} other parts untouched`, Object.keys(orig).filter((k) => !/document\.xml|core\.xml/.test(k)).every((k) => parts[k].equals(orig[k])));
  const docXml = parts["word/document.xml"].toString();
  check(`${n} escaped`, docXml.includes("Extra &lt;three&gt; words &amp; more."));
  check(`${n} keeps page setup`, docXml.includes("<w:pgSz") && docXml.includes("6A5B50"));
  check(`${n} pdf layout`, u.pdfHtml.includes(`<h1>Ryan Zhu, Piano (${n + 5} words)</h1>`) && u.pdfHtml.includes("&lt;three&gt;"));
  const relabelled = MK.relabelKit(html, file, n + 5);
  check(`${n} kit label`, relabelled.includes(`(${n + 5} words)</span><small><a href="${file.replace("docx", "pdf")}"`));
  check(`${n} only one label`, relabelled.length === html.length + String(n + 5).length - String(n).length);
}
let threw = false; try { MK.updateBio(fs.readFileSync(dir + "/Ryan-Zhu-Bio-109-words.docx").toString("base64"), [" ", ""]); } catch (e) { threw = true; }
check("empty bio refused", threw);

console.log(`mediakit: ${ok} passed, ${bad} failed`); process.exitCode = bad ? 1 : 0;
