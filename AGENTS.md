# Instructions for AI coding agents

Site Studio is Ryan Zhu's own app for editing his website, ryanzhupiano.com (repository `ryanzhu193/ryanzhupiano-site`). He describes a change, the app opens a branch and a pull request on the website repository, and "Publish" merges it. `README.md` explains the web version.

## Never do these
- Never commit or push to `main`. A push to `main` updates the web app, and if it touches `ios/` it also publishes a new iPhone app release.
- Never merge a pull request unless Ryan says so for that pull request ("merge it" or "merge for me").
- Never add anything that needs a payment card, a subscription or a paid API by default. This is Ryan's firm requirement.
- Never put passwords, tokens or keys in this repository, or ask Ryan to paste them in chat. The repository is public. His GitHub and Gemini keys live only on his devices.

## Working with Ryan
- Ryan is a classical pianist, not a coder. Never ask him to write code or type commands.
- He is usually on his phone: lead with the answer and keep routine replies short.
- For anything he must do himself, give numbered, tap-by-tap steps, what he should see when it works, and what to do if it looks different. Define each technical term the first time, and add one line on why the step is needed and how it works.

## Every change, step by step
1. Start a new branch from the latest `main`. For anything in `ios/`, the name must start with `claude/` (for example `claude/fix-preview`), whichever AI you are: the iPhone build runs only on those branches and on `main`.
2. Make the change and run the tests below.
3. Commit, push the branch, and open a pull request into `main`.
   If you cannot open pull requests, give Ryan this link with the branch name filled in, and tell him to tap the green "Create pull request" button:
   `https://github.com/ryanzhu193/site-studio/compare/main...BRANCH-NAME?expand=1`
4. Send Ryan the pull request link, a screenshot where there is something to see, and one line on what changed. Then stop and wait for him.

## Two versions of the app
**Web app** (top folder): plain HTML, CSS and JavaScript with no build step, published by GitHub Pages at ryanzhu193.github.io/site-studio. It uses the free Gemini tier by default. When `app.css` or `app.js` changes, raise its `?v=` number in both `index.html` and `sw.js`, and raise the `CACHE` name in `sw.js`.

**iPhone and iPad app** (`ios/`): SwiftUI. Ryan has no Mac, so GitHub Actions (`.github/workflows/ios.yml`) builds it unsigned, and he installs it with SideStore. Each merge to `main` that touches `ios/` publishes a release, always at `github.com/ryanzhu193/site-studio/releases/latest/download/SiteStudio.ipa`.

## Design decisions to keep
- **The AI never edits files directly in the iPhone app.** It only picks an action and fills in a form. The tested code in `ios/SiteStudio/engine.js` makes every website edit, and `mediakit.js` handles the media kit files.
- **AI choice in the iPhone app:** on-device by default. Devices with Apple Intelligence use Apple's model. Devices without it use an optional downloaded model (Qwen2.5-1.5B, run by llama.cpp, with answers held to `ios/SiteStudio/action.gbnf`) or plain forms. Gemini runs only through a switch on each request, once a key is added. It is never the automatic choice.
- **House rules the app enforces on the website:** no subfolders, no edits to `CNAME`, a new `?v=` label on every page when `style.css` or `site.js` changes, and never a direct write to the website's `main` branch.
- **The web app sends the website's `CLAUDE.md` to the AI as its rules.** Do not rename or remove that file.
- **Media kit file names stay the same** when files are rebuilt, so links already shared keep working. Only the "(N words)" labels change.

## Tests
Run both after any change to the engines or to the website's page structure:
```
node ios/tests/engine-test.cjs
node ios/tests/mediakit-test.cjs
```
`ios/tests/fixtures/` holds a copy of the website's pages. For the web app, serve the folder with `python3 -m http.server` and use pretend replies for GitHub and the AI, never Ryan's real keys. The Swift code compiles only on a Mac, so check the GitHub Actions build before saying an iPhone change works.

## Build notes
- The build uses the `macos-26-intel` machines because the Apple-chip `macos-26` queue kept cancelling runs, which emailed Ryan "failed" notices.
- Push once per finished change, because every push that touches `ios/` starts a long build.
- The Share menu extension uses an App Group that SideStore renames when installing, so the app reads the real name from `embedded.mobileprovision`. As of December 2026 this had not been tested on Ryan's iPhone.
