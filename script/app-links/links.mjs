// SPDX-License-Identifier: MIT
/* global AbortSignal, Headers, Response, URL, fetch */
const site = "https://keiraengine.com";
const pages = new Map([
  ["/", "/"],
  ["/help", "/guide/"],
  ["/guide", "/guide/"],
  ["/compatibility", "/compatibility/"],
  ["/updates", "/guide/#install"],
  ["/download", "/guide/#install"],
  ["/support", "/support/"],
  ["/privacy", "/privacy/"],
]);

const support = `
<h1>Keira support</h1>
<h2>A wallpaper is missing</h2>
<p>Check that the download has finished and the drive is connected. Open <strong>Settings → Library Locations</strong>, confirm the folder is listed and click <strong>Rescan</strong>.</p>
<h2>Playback stopped</h2>
<p>Open Keira in the menu bar. Choose <strong>Resume Playback</strong> if you paused it. If a playback rule paused it, <strong>Force Play</strong> temporarily overrides the rule.</p>
<h2>A scene won’t start</h2>
<p>Check <strong>Settings → Scene Wallpapers</strong> for missing shared assets. Some Wallpaper Engine effects are still in development. See <a href="/compatibility">wallpaper compatibility</a> for details.</p>
<h2>Pairing failed</h2>
<p>Keep Keira open on your Mac and both devices on the same trusted network. In <strong>Settings → iPhone &amp; iPad</strong>, allow pairing and scan the current QR code. Keep it private.</p>`;

const privacy = `
<h1>Privacy</h1>
<p>Keira keeps your wallpaper library, favorites and collections on your devices. You don’t need a Keira account.</p>
<h2>Online services</h2>
<p>Discover sends queries and Workshop IDs to Steam. Update checks for downloaded wallpapers also send item IDs to Steam. Optional Steam Web API keys are stored in Keychain. You can remove a key in Steam Workshop settings.</p>
<p>Apple wallpaper downloads contact Apple. To use only local copies, choose <strong>Offline</strong> for macOS wallpapers in <strong>Settings → Cache &amp; Network</strong>.</p>
<h2>Playback</h2>
<p>Audio-responsive visuals process sound levels locally without saving a recording. If you enable media sharing in <strong>Settings → Playback</strong>, supported wallpapers can read track details. Browsers can report titles even from private windows when you include them.</p>
<p>Web services are off by default. Under <strong>Wallpaper Access</strong>, you can allow lyrics searches to send the title and artist to LRCLIB. Including browsers and other players requires separate permission. Weather shares the coordinates you enter with the wallpaper and Open-Meteo.</p>
<p>Separate permissions allow artwork from the player or Spotify, fonts from jsDelivr and images from Unsplash. Each online service sees your IP address when Keira connects.</p>
<h2>Paired devices</h2>
<p>Keira uses the camera only when you choose QR pairing. Your iPhone or iPad stores a pairing token in Keychain and connects directly to your Mac. A paired device can access the shared library. Choose <strong>Forget Host</strong> on mobile to remove its saved connection. Rotate the pairing token on your Mac to disconnect all devices.</p>
<h2>Photos and motion</h2>
<p>Motion and depth processing happen on the device. Keira requests add-only Photos access to save an export. You can delete exported copies separately in Photos or Files.</p>`;

const updates = `
<h1>Keira for Mac</h1>
<p>The first public download will appear here when it’s ready. You’ll need a Mac with Apple silicon running macOS 14 or later.</p>
<p><a href="/compatibility">Check wallpaper compatibility →</a></p>`;

function page(wordmark, content, title) {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${title} · Keira</title>
<style>
:root{color-scheme:light dark;--ink:#151e32;--link:#254fb7;--rule:#dbe1eb;background:#fafbfd;color:var(--ink)}
@media(prefers-color-scheme:dark){:root{background:#10141d;--ink:#eef2fc;--link:#99baff;--rule:#343d50}}
body{font:1.08rem/1.6 system-ui,sans-serif;max-width:39rem;margin:0 auto;padding:clamp(1.25rem,6vw,5rem) 1.4rem}
svg{display:block;width:6rem;height:auto}svg [fill]{fill:var(--ink)}
h1{font-size:clamp(2rem,6vw,3.15rem);letter-spacing:-.035em;margin:1.2em 0 .4em;line-height:1.1}
h2{font-size:1.24rem;letter-spacing:-.02em;line-height:1.25;margin:1.65em 0 .35em}
p{margin:.5em 0 1em}a{color:var(--link);text-underline-offset:.2em}
nav{margin-top:2.5rem;border-top:1px solid var(--rule);padding-top:1rem;display:flex;flex-wrap:wrap;gap:.5rem 1.5rem;font-size:.95rem}
nav a{padding:.5rem 0}
@media(max-width:26rem){nav{display:grid;grid-template-columns:1fr 1fr;gap:.25rem 1rem}nav a{padding:.7rem 0}}
</style></head><body>
<header><a href="${site}/" aria-label="Keira homepage">${wordmark}</a></header>
<main>${content}</main>
<nav aria-label="Keira"><a href="/help">Mac guide</a><a href="/updates">Updates</a><a href="/support">Support</a><a href="/privacy">Privacy</a></nav>
</body></html>`;
}

// Older installations need working links through website migrations. Only send
// visitors to an existing page on the production site. Never forward queries,
// cookies or app headers, and never infer a download URL from a release tag.
export async function respond(request, wordmark, get = fetch) {
  if (!["GET", "HEAD"].includes(request.method)) {
    return new Response(null, { status: 405, headers: { Allow: "GET, HEAD" } });
  }
  const path = new URL(request.url).pathname.replace(/\/$/, "") || "/";
  const target = pages.get(path);
  if (!target) return new Response(null, { status: 404 });

  const headers = new Headers({
    "Cache-Control": "public, max-age=120",
    "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff",
    "X-Robots-Tag": "noindex",
  });
  const installation = target.endsWith("#install");
  const fallback = new Map([
    ["/privacy/", { title: "Privacy", content: privacy }],
    ["/support/", { title: "Support", content: support }],
    ["/guide/#install", { title: "Updates", content: updates }],
  ]).get(target);

  if (fallback) {
    let ready = false;
    let unavailable;
    try {
      const response = await get(site + target.split("#")[0], {
        method: installation ? "GET" : "HEAD",
        redirect: "manual", signal: AbortSignal.timeout(3500),
      });
      unavailable = !response.ok && response.status !== 404;
      ready = response.status === 200 && response.headers.get("content-type")?.includes("text/html")
        && (!installation || (await response.text()).includes('id="install"'));
    } catch {
      unavailable = true;
    }
    if (!ready) {
      const content = unavailable && installation
        ? "<h1>Keira for Mac</h1><p>We couldn’t check for updates. Please try again in a few minutes.</p>"
        : fallback.content;
      headers.set("Content-Type", "text/html; charset=utf-8");
      headers.set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'");
      return new Response(request.method === "HEAD" ? null : page(wordmark, content, fallback.title), { headers });
    }
  }
  headers.set("Location", site + target);
  return new Response(null, { status: 302, headers });
}
