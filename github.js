// Talking to GitHub, where the website's files live.
// Every change goes on its own new branch with a pull request; nothing is ever
// written straight to the main branch. "Publish" merges that pull request.

const API = "https://api.github.com";

export class GitHubError extends Error {
  constructor(message, status) {
    super(message);
    this.status = status;
  }
}

// Files the AI can read and edit as text.
const TEXT_EXT = /\.(html?|css|js|mjs|json|webmanifest|md|txt|xml|svg|csv|yml|yaml)$/i;
const TEXT_NAMES = new Set(["CNAME", ".nojekyll"]);
const MAX_TEXT_BYTES = 300_000;

export function isTextPath(path) {
  const name = path.split("/").pop();
  return TEXT_EXT.test(name) || TEXT_NAMES.has(name);
}

export function b64ToText(b64) {
  const bin = atob(b64.replace(/\s/g, ""));
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return new TextDecoder().decode(bytes);
}

export function textToB64(text) {
  return bytesToB64(new TextEncoder().encode(text));
}

export function bytesToB64(bytes) {
  let bin = "";
  for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
  return btoa(bin);
}

async function inBatches(items, size, fn) {
  const out = [];
  for (let i = 0; i < items.length; i += size) out.push(...(await Promise.all(items.slice(i, i + size).map(fn))));
  return out;
}

export class GitHub {
  constructor(token, repo) {
    this.token = (token || "").trim();
    this.repo = (repo || "").trim().replace(/^https?:\/\/github\.com\//, "").replace(/\.git$/, "").replace(/\/+$/, "");
  }

  async req(path, { method = "GET", body, signal } = {}) {
    const headers = {
      Accept: "application/vnd.github+json",
      Authorization: `Bearer ${this.token}`,
      "X-GitHub-Api-Version": "2022-11-28",
    };
    if (body !== undefined) headers["Content-Type"] = "application/json";
    let res;
    try {
      res = await fetch(API + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body), cache: "no-store", signal });
    } catch (err) {
      if (err?.name === "AbortError") throw new GitHubError("Cancelled.", 0);
      throw new GitHubError("Could not reach GitHub. Check your internet connection and try again.", 0);
    }
    if (res.status === 204) return null;
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new GitHubError(this.explain(res.status, data?.message || ""), res.status);
    return data;
  }

  explain(status, message) {
    if (status === 401) return "The GitHub token was not accepted. It may have expired; make a new one and paste it in Settings.";
    if (status === 403 && /rate limit/i.test(message)) return "GitHub says too many requests. Wait a few minutes and try again.";
    if (status === 403) return "The GitHub token is missing a permission. It needs Contents and Pull requests set to Read and write.";
    if (status === 404) return `GitHub could not find the website project "${this.repo}". Check its name in Settings, and that the token was made for it.`;
    return `GitHub said: ${message || "error " + status}`;
  }

  get r() {
    return `/repos/${this.repo}`;
  }

  async test() {
    const info = await this.req(this.r);
    if (info.permissions && !info.permissions.push)
      throw new GitHubError("The GitHub token can read the website but cannot save changes. Give it Contents: Read and write.", 403);
    return `GitHub token works (${info.full_name}).`;
  }

  // Read the whole site as it is on the main branch now.
  async loadSite({ signal, onProgress } = {}) {
    const info = await this.req(this.r, { signal });
    const branch = info.default_branch;
    const ref = await this.req(`${this.r}/git/ref/heads/${encodeURIComponent(branch)}`, { signal });
    const sha = ref.object.sha;
    const commit = await this.req(`${this.r}/git/commits/${sha}`, { signal });
    const tree = await this.req(`${this.r}/git/trees/${commit.tree.sha}?recursive=1`, { signal });
    const blobs = tree.tree.filter((t) => t.type === "blob");
    const textItems = blobs.filter((b) => isTextPath(b.path) && b.size <= MAX_TEXT_BYTES);
    let done = 0;
    const texts = await inBatches(textItems, 6, async (b) => {
      const blob = await this.req(`${this.r}/git/blobs/${b.sha}`, { signal });
      onProgress?.(++done, textItems.length);
      return [b.path, b64ToText(blob.content)];
    });
    const text = Object.fromEntries(texts);
    const others = blobs.filter((b) => !(b.path in text)).map((b) => ({ path: b.path, size: b.size }));
    const cname = (text.CNAME || "").trim().split(/\s+/)[0] || "";
    const liveUrl = cname ? `https://${cname}/` : `https://${this.repo.split("/")[0]}.github.io/${this.repo.split("/")[1]}/`;
    return { branch, sha, text, others, allPaths: new Set(blobs.map((b) => b.path)), liveUrl, htmlUrl: info.html_url, rawBase: `https://raw.githubusercontent.com/${this.repo}/${sha}/` };
  }

  /**
   * Save changes on a new branch and open a pull request.
   * changes: { path: { text } | { base64 } | { deleted: true } }
   */
  async propose({ baseSha, baseBranch, changes, branchName, title, body, onStatus }) {
    if (!branchName || branchName === baseBranch) throw new GitHubError("Refusing to save straight to the main branch.", 0);
    if (changes.CNAME?.deleted) throw new GitHubError("Refusing to delete CNAME (it connects your domain).", 0);
    const baseCommit = await this.req(`${this.r}/git/commits/${baseSha}`);
    onStatus?.("Uploading files");
    const entries = await inBatches(Object.entries(changes), 4, async ([path, c]) => {
      if (c.deleted) return { path, mode: "100644", type: "blob", sha: null };
      const blob = await this.req(`${this.r}/git/blobs`, {
        method: "POST",
        body: { content: c.base64 ?? textToB64(c.text), encoding: "base64" },
      });
      return { path, mode: "100644", type: "blob", sha: blob.sha };
    });
    const tree = await this.req(`${this.r}/git/trees`, { method: "POST", body: { base_tree: baseCommit.tree.sha, tree: entries } });
    const commit = await this.req(`${this.r}/git/commits`, { method: "POST", body: { message: title, tree: tree.sha, parents: [baseSha] } });
    onStatus?.("Creating the proposed change");
    await this.req(`${this.r}/git/refs`, { method: "POST", body: { ref: `refs/heads/${branchName}`, sha: commit.sha } });
    const pr = await this.req(`${this.r}/pulls`, { method: "POST", body: { title, head: branchName, base: baseBranch, body } });
    return pr;
  }

  listOpen() {
    return this.req(`${this.r}/pulls?state=open&per_page=50`);
  }

  async publish(pr) {
    try {
      await this.req(`${this.r}/pulls/${pr.number}/merge`, { method: "PUT", body: { merge_method: "squash", commit_title: pr.title } });
    } catch (err) {
      if (err.status === 405 || err.status === 409)
        throw new GitHubError("This change clashes with another change published after it was made. Discard it and ask for it again.", err.status);
      throw err;
    }
    await this.deleteBranch(pr.head.ref);
  }

  async discard(pr) {
    await this.req(`${this.r}/pulls/${pr.number}`, { method: "PATCH", body: { state: "closed" } });
    await this.deleteBranch(pr.head.ref);
  }

  async deleteBranch(name) {
    try {
      await this.req(`${this.r}/git/refs/heads/${name.split("/").map(encodeURIComponent).join("/")}`, { method: "DELETE" });
    } catch {
      /* the branch may already be gone; that is fine */
    }
  }
}
