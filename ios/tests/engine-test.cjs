const fs = require("fs"); const vm = require("vm");
const ctx = { console }; vm.createContext(ctx);
vm.runInContext(fs.readFileSync(__dirname + "/../SiteStudio/engine.js", "utf8"), ctx);
const E = ctx.SiteEngine; const dir = __dirname + "/fixtures";
const files = {}; for (const f of fs.readdirSync(dir)) if (/\.(html|css|js|md|xml|txt)$/.test(f) || f === "CNAME") files[f] = fs.readFileSync(dir + "/" + f, "utf8");
let ok = 0, bad = 0; const check = (name, cond, extra) => { if (cond) ok++; else { bad++; console.log("FAIL", name, extra || ""); } };
const s = E.summarize(files);
check("upcoming parsed", s.performances.upcoming.length === 1, s.performances.upcoming);
check("past parsed", s.performances.past.length === 5, s.performances.past.length);
console.log("upcoming:", JSON.stringify(s.performances.upcoming[0]));
console.log("past[1]:", JSON.stringify(s.performances.past[1]));
check("recordings", s.recordings.length === 4);
console.log("blocks:", s.textBlocks.length, s.textBlocks.slice(0, 12).map(b => b.id + " " + b.tag + " " + b.text.slice(0, 40)));
console.log("photos:", s.photos.map(p => p.id));
console.log("docs:", s.documents.map(d => d.id + " / " + d.group + " / " + d.label));
const brief = E.brief(files, "2026-12-16"); console.log("brief chars:", brief.length); 
// round trip: apply nothing-changing edit keeps file identical
const today = "2026-12-16";
let r = E.apply(files, { kind: "addPerformance", date: "14 March 2027", city: "London", venue: "Wigmore Hall", programme: ["Beethoven: Sonata, Op. 13 (Pathétique)", "***", "Chopin: 4 Ballades"], ensemble: "", ticketsUrl: "wigmore-hall.org.uk/x" }, { today });
check("add ok", !r.errors.length, r.errors);
const ph = r.changes["performances.html"].text;
check("only perf changed", Object.keys(r.changes).join() === "performances.html", Object.keys(r.changes));
const s2 = E.summarize(Object.assign({}, files, { "performances.html": ph }));
check("order", s2.performances.upcoming.map(p => p.date).join("|") === "14 March 2027|7 May 2027", s2.performances.upcoming.map(p => p.date));
check("past unchanged", s2.performances.past.length === s.performances.past.length);
const added = s2.performances.upcoming[0]; check("tix https", added.ticketsUrl === "https://wigmore-hall.org.uk/x", added.ticketsUrl);
check("interval", ph.includes('<li class="iv" aria-label="Interval">***</li>'));
// diff size: lines changed
const dl = ph.split("\n").length - files["performances.html"].split("\n").length; console.log("added lines:", dl);
console.log(r.summary, r.notes);
// past concert
r = E.apply(files, { kind: "addPerformance", date: "2026-11-02", city: "Paris", venue: "Salle Cortot", programme: [], ticketsUrl: "https://x" }, { today });
const s3 = E.summarize(Object.assign({}, files, r.changes["performances.html"] ? { "performances.html": r.changes["performances.html"].text } : {}));
check("past insert order", s3.performances.past[0].date === "2 November 2026", s3.performances.past.slice(0,2).map(p=>p.date)); console.log(r.notes);
// edit
const up = s.performances.upcoming[0];
r = E.apply(files, { kind: "editPerformance", target: up.id, date: up.date, city: up.city, venue: "Woolsey Hall, Yale", programme: up.programme, ensemble: up.ensemble, ticketsUrl: up.ticketsUrl }, { today });
check("edit ok", !r.errors.length, r.errors);
const s4 = E.summarize(Object.assign({}, files, { "performances.html": r.changes["performances.html"].text }));
check("edit applied", s4.performances.upcoming[0].venue === "Woolsey Hall, Yale" && s4.performances.upcoming[0].ensemble === up.ensemble && s4.performances.upcoming[0].ticketsUrl === up.ticketsUrl);
// remove
r = E.apply(files, { kind: "removePerformance", target: s.performances.past[2].id }, { today });
const s5 = E.summarize(Object.assign({}, files, { "performances.html": r.changes["performances.html"].text }));
check("remove", s5.performances.past.length === s.performances.past.length - 1);
// move past (pretend today is 2027-06-01)
r = E.apply(files, { kind: "movePastPerformances" }, { today: "2027-06-01" });
const s6 = E.summarize(Object.assign({}, files, { "performances.html": r.changes["performances.html"].text }));
check("moved", s6.performances.upcoming.length === 0 && s6.performances.past[0].date === "7 May 2027" && !s6.performances.past[0].ticketsUrl, JSON.stringify(s6.performances.past[0]));
check("move none", E.apply(files, { kind: "movePastPerformances" }, { today }).errors.length === 1);
// recordings
r = E.apply(files, { kind: "addRecording", url: "https://youtu.be/dQw4w9WgXcQ?si=abc", title: "Hastings Final, 2026", subtitle: "Rachmaninoff" });
check("rec add", !r.errors.length && E.summarize(Object.assign({}, files, { "recordings.html": r.changes["recordings.html"].text })).recordings[0].youtubeId === "dQw4w9WgXcQ", r.errors);
r = E.apply(files, { kind: "removeRecording", target: s.recordings[1].id });
check("rec remove", E.summarize(Object.assign({}, files, { "recordings.html": r.changes["recordings.html"].text })).recordings.length === 3);
// edit text
const bio = s.textBlocks.find(b => b.page === "about.html" && b.tag === "p" && b.text.startsWith("Canadian"));
r = E.apply(files, { kind: "editText", target: bio.id, text: "Canadian pianist Ryan Zhu began his studies at <em>four</em> & more <script>x</script>" });
const ah = r.changes["about.html"].text; check("text edit", ah.includes("<p>Canadian pianist Ryan Zhu began his studies at <em>four</em> &amp; more x</p>"), r.notes);
check("text only about", Object.keys(r.changes).join() === "about.html");
// photo
const att = [{ name: "new-portrait.jpg", mime: "image/jpeg", base64: "AAAA", width: 1200, height: 1500 }];
r = E.apply(files, { kind: "replacePhoto", target: "about.html|about-portrait.jpg", file: "new-portrait.jpg", alt: "" }, { attachments: att });
check("photo", r.changes["about.html"].text.includes('src="new-portrait.jpg" alt="Ryan Zhu on a pebble beach by a pier, arms crossed, smiling" width="1200" height="1500"') && r.changes["new-portrait.jpg"], r.errors);
r = E.apply(files, { kind: "replacePhoto", target: "index.html|hero-piano.jpg", file: "new-portrait.jpg" }, { attachments: att });
check("hero both + og", (r.changes["index.html"].text.match(/new-portrait\.jpg/g) || []).length === 4, (r.changes["index.html"].text.match(/new-portrait\.jpg/g) || []).length);
// documents
const att2 = [{ name: "Ryan-Zhu-Press-Release.pdf", mime: "application/pdf", base64: "AAAA" }];
r = E.apply(files, { kind: "addDocument", group: "Resume", label: "Press release", file: att2[0].name }, { attachments: att2 });
check("doc add", !r.errors.length && E.summarize(Object.assign({}, files, { "media-kit.html": r.changes["media-kit.html"].text })).documents.some(d => d.label === "Press release" && d.group === "Resume"), r.errors);
r = E.apply(files, { kind: "addDocument", group: "Press", label: "Press release", file: att2[0].name }, { attachments: att2 });
check("doc new group", E.summarize(Object.assign({}, files, { "media-kit.html": r.changes["media-kit.html"].text })).documentGroups.includes("Press"));
r = E.apply(files, { kind: "updateDocument", target: "doc:Ryan-Zhu-Resume.pdf", file: "new.pdf" }, { attachments: [{ name: "new.pdf", mime: "application/pdf", base64: "BBBB" }] });
check("doc update", r.changes["Ryan-Zhu-Resume.pdf"] && Object.keys(r.changes).length === 1, JSON.stringify(r));
// preview + diff
r = E.apply(files, { kind: "addRecording", url: "dQw4w9WgXcQ", title: "T" });
const pv = E.preview("recordings.html", Object.assign({}, files, { "recordings.html": r.changes["recordings.html"].text }), [], "https://raw.githubusercontent.com/x/y/sha/", files["recordings.html"]);
check("preview", pv.includes("<base href=") && pv.includes("studio-change") && pv.includes("<style>"));
check("diff", E.diff(files, r.changes).includes('class="ln add"'));
check("parseDate", E.parseDate("March 14, 2027") === "2027-03-14" && E.parseDate("31 February 2027") === "");
console.log(`\n${ok} passed, ${bad} failed`); process.exitCode = bad ? 1 : 0;
console.log("\nBRIEF:\n" + brief);
const b64 = vm.runInContext('SiteEngine.preview("x.html", {"x.html":"<head></head>","site.js":"é ok €"}, [], "b", undefined)', ctx);
const m = b64.match(/base64,([^"]*)/); console.log("b64 roundtrip:", m ? Buffer.from(m[1], "base64").toString() : "none (no script tag)");
const t2 = vm.runInContext('(function(){var s="";for(var i=0;i<5;i++){s+=SiteEngine.preview("p.html",{"p.html":"<head><script src=\\"site.js?v=1\\"></script></head>","site.js":"x".repeat(i)+"é€"},[],"b")}return s})()', ctx);
console.log([...t2.matchAll(/base64,([^"]*)/g)].map(m => Buffer.from(m[1], "base64").toString()).join(" | "));
