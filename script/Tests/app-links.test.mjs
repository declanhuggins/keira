// SPDX-License-Identifier: MIT
/* global Request, Response */
import assert from "node:assert/strict";
import test from "node:test";
import { respond } from "../app-links/links.mjs";

const request = (path, get, method = "GET") => respond(
  new Request("https://app.keiraengine.com" + path, { method, headers: { Cookie: "private" } }),
  "<svg></svg>", get,
);
const html = (body) => new Response(body, { headers: { "Content-Type": "text/html; charset=utf-8" } });
const missing = () => new Response(null, { status: 404 });

test("an older production site still provides help, privacy and support", async () => {
  for (const [from, to] of [["/", "/"], ["/help/", "/guide/"], ["/compatibility", "/compatibility/"]]) {
    const response = await request(from, missing);
    assert.equal(response.status, 302);
    assert.equal(response.headers.get("location"), "https://keiraengine.com" + to);
  }
  for (const [path, heading] of [["/privacy", "Privacy"], ["/support/", "Keira support"]]) {
    const response = await request(path, missing);
    assert.equal(response.status, 200);
    const body = await response.text();
    assert.ok(body.includes("<h1>" + heading + "</h1>"));
    assert.doesNotMatch(body, /Pairing failed|allow pairing and scan/);
    assert.equal((await request(path, missing, "HEAD")).body, null);
  }
});

test("fallback privacy explains optional wallpaper services", async () => {
  const body = await (await request("/privacy", missing)).text();
  for (const term of ["off by default", "private windows", "LRCLIB", "Open-Meteo", "jsDelivr", "Unsplash"]) {
    assert.ok(body.includes(term), term);
  }
});

test("no public download is inferred from a legacy guide or a network failure", async () => {
  for (const [get, message] of [
    [() => html("<h1>Mac guide</h1>"), /macOS 26 or later.*Download Keira for Mac/],
    [() => { throw Error("offline"); }, /try again/],
  ]) {
    const body = await (await request("/updates", get)).text();
    assert.match(body, message);
    assert.doesNotMatch(body, /github\.com|\.zip|first public download/);
  }
});

test("only the new production pages get redirects without incoming parameters or cookies", async () => {
  for (const [from, to] of [
    ["/updates", "/guide/#install"], ["/download", "/guide/#install"],
    ["/support", "/support/"], ["/privacy/", "/privacy/"],
  ]) {
    const response = await request(from + "?next=https://example.org", (url, init) => {
      assert.equal(url, "https://keiraengine.com" + to.split("#")[0]);
      assert.equal(init.headers, undefined);
      assert.equal(init.redirect, "manual");
      return html('<section id="install">');
    });
    assert.equal(response.status, 302);
    assert.equal(response.headers.get("location"), "https://keiraengine.com" + to);
  }
});

test("rejects alternate destinations, unsafe methods and off-site redirects", async () => {
  assert.equal((await request("//example.org", missing)).status, 404);
  assert.equal((await request("/support", missing, "POST")).status, 405);
  const response = await request("/privacy", () => Response.redirect("https://example.org"));
  assert.equal(response.status, 200);
  assert.equal(response.headers.has("location"), false);
});
