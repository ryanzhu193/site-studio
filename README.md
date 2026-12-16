# Site Studio

A small app for editing ryanzhupiano.com by describing changes in plain English.
It runs in the browser and can be added to an iPhone or iPad Home Screen. There is
no server and nothing to pay for by default: the page talks straight to Google's Gemini
free tier (or, optionally, Anthropic's paid Claude API) and to GitHub, with keys that are
stored only on the device that uses it. With "Automatic", the app picks the newest free
Gemini Flash model the key can use and moves to the next one if Google says a model's free
limit is used up.

How a change works:
1. Type the change (and attach a photo or PDF if needed).
2. The app reads every text file of the website from GitHub and sends them, with the
   site's rules file (CLAUDE.md), to the AI.
3. The AI either asks one question, or proposes one to three options. The app checks
   each option fits the files exactly (asking the AI to correct it once if not), and
   enforces the house rules: no subfolders, never touch CNAME, and a new `?v=` label
   on every page whenever style.css or site.js changes.
4. A live preview shows the new page (scrolled to the change), the current page, or
   the exact line-by-line changes.
5. Approving saves the change on a new branch with a pull request. Nothing goes to the
   main branch until "Publish" merges that pull request. Unpublished changes are listed
   under "Waiting".

Files: `index.html` (screens), `app.css`, `app.js` (flow), `ai.js` (AI providers; add
another company there), `github.js`, `prompt.js` (instructions to the AI), `edits.js`
(applying edits, preview, differences), `anthropic-sdk.js` and `gemini-sdk.js` (the official
JavaScript libraries, @anthropic-ai/sdk 1.21.0 and @google/genai 3.10.0, bundled for the
browser and loaded only when used), `sw.js` and
`manifest.webmanifest` (Home Screen app).
