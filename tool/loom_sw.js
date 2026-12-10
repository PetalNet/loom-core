// Loom's service worker: an offline shell for loom-web. ui/tool/build_web.sh
// fills in RELEASE (the build's commit) and PRECACHE (the files this
// release's index.html and bootstrap load first) and writes it as /sw.js.
//
// - Hashed paths (app/<hash>/, pkg/<hash>/) never change: cache first.
// - The page, the bootstrap and other unhashed files: network first, so a
//   deploy shows up on the next load; the cache answers only offline.
// - version.json, link previews (/_preview/), Matrix, analytics and every
//   other origin: untouched. A preview is one link's data, not part of the
//   shell, and its own HTTP cache rules apply.
// - The offline fallback matches a request's full URL, query included; only
//   the page and hashed files ignore the query. Matching /_preview/preview by
//   path alone gave one link's preview to every other link whose fetch
//   failed (Eli 12-09: a GitHub link showed a Christmas carols card).
// - loom-web sits behind Authentik. A login redirect or any other non-200
//   response is passed through and never cached.
// - A new release installs beside the old one and waits. The app's "New
//   version of Loom · Reload" bar sends "skip-waiting"; activation keeps
//   the previous release's cache so tabs still on it keep loading.
const RELEASE = "__LOOM_RELEASE__";
const PRECACHE = __LOOM_PRECACHE__;
const CACHE = `loom-${RELEASE}`;
const RELEASES = "loom-releases";

const hashed = (p) => /^\/(app|pkg)\/[0-9a-f]{64}\//.test(p);

// Only a plain same-origin 200 is worth keeping: not a redirect to login,
// not an error page, not a partial range.
const keepable = (res) => res.ok && res.status === 200 && res.type === "basic" && !res.redirected;

self.addEventListener("install", (event) => {
  event.waitUntil((async () => {
    const cache = await caches.open(CACHE);
    for (const url of PRECACHE) {
      // A hashed file the last release already has is the same bytes.
      const had = hashed(url) && (await caches.match(url));
      if (had) {
        await cache.put(url, had);
        continue;
      }
      const res = await fetch(url, { cache: "no-cache", credentials: "same-origin", redirect: "error" });
      if (!keepable(res)) throw new Error(`precache ${url}: HTTP ${res.status}`);
      await cache.put(url, res);
    }
  })());
});

self.addEventListener("activate", (event) => {
  event.waitUntil((async () => {
    // Newest first: this release, then the one it replaces.
    const meta = await caches.open(RELEASES);
    const seen = await meta.match("/releases");
    const before = seen ? await seen.json() : [];
    const keep = [CACHE, ...before.filter((c) => c !== CACHE)].slice(0, 2);
    await meta.put("/releases", new Response(JSON.stringify(keep)));
    for (const name of await caches.keys()) {
      if (name !== RELEASES && !keep.includes(name)) await caches.delete(name);
    }
    // Earlier releases stored link previews; none should answer again.
    for (const name of keep) {
      // open() would create a release cache cleared since, left empty.
      if (!(await caches.has(name))) continue;
      const cache = await caches.open(name);
      for (const req of await cache.keys()) {
        if (new URL(req.url).pathname.startsWith("/_preview/")) await cache.delete(req);
      }
    }
    await self.clients.claim();
  })());
});

self.addEventListener("message", (event) => {
  if (event.data === "skip-waiting") self.skipWaiting();
});

self.addEventListener("fetch", (event) => {
  const req = event.request;
  if (req.method !== "GET") return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;
  const path = url.pathname;
  if (path === "/version.json" || path === "/sw.js" || path.startsWith("/_preview/") ||
    path.startsWith("/outpost.goauthentik.io/")) return;
  if (req.headers.has("range")) return;
  if (req.mode === "navigate") return event.respondWith(page(req));
  if (hashed(path)) return event.respondWith(cacheFirst(req));
  event.respondWith(networkFirst(req));
});

async function lookup(req, ignoreSearch = false) {
  return (await (await caches.open(CACHE)).match(req, { ignoreSearch })) ??
    (await caches.match(req, { ignoreSearch }));
}

async function store(req, res) {
  if (keepable(res)) await (await caches.open(CACHE)).put(req, res.clone());
  return res;
}

// Navigations keep the browser's own redirect handling (a 302 to login
// reaches the page as before). Offline, any app route gets the cached page.
async function page(req) {
  try {
    const res = await fetch(req);
    if (keepable(res)) await (await caches.open(CACHE)).put("/", res.clone());
    return res;
  } catch (e) {
    return (await lookup(new Request("/"), true)) ?? (await lookup(new Request("/index.html"), true)) ??
      Response.error();
  }
}

async function cacheFirst(req) {
  return (await lookup(req, true)) ?? store(req, await fetch(req));
}

// The bootstrap and the other unhashed files (assets, canvaskit, splash) are
// refreshed on every load and kept once seen, so an offline reload has them.
async function networkFirst(req) {
  try {
    return await store(req, await fetch(req));
  } catch (e) {
    const hit = await lookup(req);
    if (hit) return hit;
    throw e;
  }
}
