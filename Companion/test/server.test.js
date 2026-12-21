import assert from "node:assert/strict";
import fs from "node:fs";
import {
  chmod,
  mkdir,
  readdir,
  readFile,
  rename,
  rm,
  stat,
  symlink,
  writeFile,
} from "node:fs/promises";
import http from "node:http";
import path from "node:path";
import test from "node:test";

import {
  buildBoundedManifest,
  createCompanionServer,
  loadOrCreatePairingToken,
  MAX_ENCODED_MANIFEST_BYTES,
  MAX_PAIRING_TOKEN_BYTES,
} from "../src/server.js";
import { addWorkshopItem, makeFixture } from "./fixture.js";
import { defaultRequestFilePath } from "../src/requests.js";
import { defaultPairingTokenPath } from "../src/steam.js";
import { migrateStateDirectory } from "../src/state.js";

const TOKEN = "test-pairing-token-at-least-twenty-characters";

test("normalizes the state directory once and preserves both the token and queue", async (t) => {
  const { temporaryRoot } = await makeFixture(t);
  const environment = { LOCALAPPDATA: temporaryRoot };
  const current = path.join(temporaryRoot, "Keira Companion");
  assert.equal(defaultPairingTokenPath(environment), path.join(current, "pairing-token"));
  const legacy = path.join(temporaryRoot, "KEIRA Companion");
  const keiraTokenFile = path.join(legacy, "pairing-token");
  await mkdir(path.dirname(keiraTokenFile), { recursive: true });
  await writeFile(keiraTokenFile, `${TOKEN}\n`, { mode: 0o600 });
  await writeFile(path.join(legacy, "requests.json"), "[]");

  assert.equal(await loadOrCreatePairingToken(defaultPairingTokenPath(environment)), TOKEN);
  assert.equal(await readFile(defaultRequestFilePath(environment), "utf8"), "[]");
  assert.equal((await readFile(path.join(current, "pairing-token"), "utf8")).trim(), TOKEN);
  assert.equal(defaultPairingTokenPath(environment), path.join(current, "pairing-token"));
  assert.deepEqual((await readdir(temporaryRoot)).filter((name) => /keira companion/iu.test(name)), ["Keira Companion"]);
});

test("leaves existing state usable if the directory cannot be renamed", async (t) => {
  const { temporaryRoot } = await makeFixture(t);
  const environment = { LOCALAPPDATA: temporaryRoot };
  const legacy = path.join(temporaryRoot, "KEIRA Companion");
  await mkdir(legacy);
  await writeFile(path.join(legacy, "pairing-token"), TOKEN, { mode: 0o600 });
  t.mock.method(fs, "renameSync", () => { throw new Error("Directory is busy"); });
  assert.equal(await loadOrCreatePairingToken(defaultPairingTokenPath(environment)), TOKEN);
  assert.ok((await readdir(temporaryRoot)).includes("KEIRA Companion"));
});

test("does not replace or merge separate state directories", async (t) => {
  const { temporaryRoot } = await makeFixture(t);
  // Distinct names exercise the case-sensitive behavior on every volume.
  const legacy = path.join(temporaryRoot, "Previous");
  const current = path.join(temporaryRoot, "Keira Companion");
  await mkdir(legacy);
  await mkdir(current);
  await writeFile(path.join(legacy, "requests.json"), "[]");
  assert.equal(migrateStateDirectory(current, legacy), current);
  assert.deepEqual(await readdir(current), []);
  assert.deepEqual(await readdir(legacy), ["requests.json"]);
});

test("rejects a linked state directory", async (t) => {
  const { temporaryRoot } = await makeFixture(t);
  const target = path.join(temporaryRoot, "target");
  await mkdir(target);
  await symlink(target, path.join(temporaryRoot, "Keira Companion"), "junction");
  const environment = { LOCALAPPDATA: temporaryRoot };
  assert.throws(() => defaultPairingTokenPath(environment), /state directory/);
  assert.throws(() => defaultRequestFilePath(environment), /state directory/);
});

test("rejects oversized, malformed, or non-private persisted pairing tokens", async (t) => {
  const { temporaryRoot } = await makeFixture(t);
  const oversized = path.join(temporaryRoot, "oversized-token");
  await writeFile(oversized, "x".repeat(MAX_PAIRING_TOKEN_BYTES + 3), { mode: 0o600 });
  await assert.rejects(loadOrCreatePairingToken(oversized));

  const malformed = path.join(temporaryRoot, "malformed-token");
  await writeFile(malformed, ` ${TOKEN}\n`, { mode: 0o600 });
  await assert.rejects(loadOrCreatePairingToken(malformed));

  if (process.platform !== "win32") {
    const publicToken = path.join(temporaryRoot, "public-token");
    await writeFile(publicToken, `${TOKEN}\n`, { mode: 0o600 });
    await chmod(publicToken, 0o644);
    await assert.rejects(loadOrCreatePairingToken(publicToken));
  }
});

test("rejects a linked persisted pairing-token file", async (t) => {
  const { temporaryRoot } = await makeFixture(t);
  const target = path.join(temporaryRoot, "target-token");
  const linked = path.join(temporaryRoot, "linked-token");
  await writeFile(target, `${TOKEN}\n`, { mode: 0o600 });
  try {
    await symlink(target, linked);
  } catch (error) {
    if (error?.code === "EPERM") {
      t.skip("Creating symlinks requires additional privileges on this Windows host");
      return;
    }
    throw error;
  }
  await assert.rejects(loadOrCreatePairingToken(linked));
});

async function startFixtureServer(t, serverOptions = {}) {
  const { temporaryRoot, steamRoot } = await makeFixture(t);
  const itemRoot = await addWorkshopItem(steamRoot, "1234");
  const requestFile = serverOptions.requestFile || path.join(temporaryRoot, "requests.json");
  const companion = createCompanionServer({
    steamRoot,
    token: TOKEN,
    ...serverOptions,
    requestFile,
  });
  const address = await companion.listen({ host: "127.0.0.1", port: 0 });
  t.after(() => companion.close());
  return {
    baseURL: `http://127.0.0.1:${address.port}`,
    temporaryRoot,
    itemRoot,
    requestFile,
    steamRoot,
    companion,
  };
}

function authorizedHeaders(extra = {}) {
  return { Authorization: `Bearer ${TOKEN}`, ...extra };
}

function rawRequest(baseURL, requestPath) {
  const url = new URL(baseURL);
  return new Promise((resolve, reject) => {
    const request = http.request({
      hostname: url.hostname,
      port: url.port,
      method: "GET",
      path: requestPath,
      headers: authorizedHeaders(),
    }, (response) => {
      const chunks = [];
      response.on("data", (chunk) => chunks.push(chunk));
      response.on("end", () => resolve({
        status: response.statusCode,
        body: Buffer.concat(chunks).toString("utf8"),
      }));
    });
    request.on("error", reject);
    request.end();
  });
}

test("requires the pairing token and serves a Swift-friendly manifest", async (t) => {
  const { baseURL } = await startFixtureServer(t);
  const unauthorized = await fetch(`${baseURL}/v1/manifest`);
  assert.equal(unauthorized.status, 401);

  const response = await fetch(`${baseURL}/v1/manifest`, { headers: authorizedHeaders() });
  assert.equal(response.status, 200);
  const manifest = await response.json();
  assert.equal(manifest.protocolVersion, 1);
  assert.equal(manifest.appId, "431960");
  assert.equal(manifest.items[0].id, "1234");
  assert.equal(manifest.items[0].description, "Fixture description");
  assert.equal(manifest.items[0].contentRating, "everyone");
  assert.equal(manifest.items[0].root, undefined);
  assert.equal(
    manifest.items[0].files.find((file) => file.path === "index.html").sha256,
    "6e1db618a558fc57402ac36b4657fbae161a4fb5cb4f8f2d106c3c644aa02e8c",
  );
  assert.match(
    manifest.items[0].files.find((file) => file.path === "index.html").downloadPath,
    /^\/v1\/items\/1234\/files\//u,
  );

  const head = await fetch(`${baseURL}/v1/manifest`, {
    method: "HEAD",
    headers: authorizedHeaders(),
  });
  assert.equal(head.status, 200);
  assert.equal(await head.text(), "");
});

test("never emits an iOS-unsyncable oversized manifest", async (t) => {
  const maximumManifestBytes = 512;
  const { baseURL } = await startFixtureServer(t, { maximumManifestBytes });
  const response = await fetch(`${baseURL}/v1/manifest`, { headers: authorizedHeaders() });
  const bytes = Buffer.from(await response.arrayBuffer());
  const manifest = JSON.parse(bytes.toString("utf8"));

  assert.equal(response.status, 200);
  assert.equal(bytes.length <= maximumManifestBytes, true);
  assert.equal(bytes.length < MAX_ENCODED_MANIFEST_BYTES, true);
  assert.deepEqual(manifest.items, []);
  assert.equal(
    manifest.warnings.some((warning) => warning.code === "MANIFEST_ITEMS_OMITTED"),
    true,
  );

  const hiddenFile = await fetch(`${baseURL}/v1/items/1234/files/index.html`, {
    headers: authorizedHeaders(),
  });
  assert.equal(hiddenFile.status, 404);
  const handoff = await fetch(`${baseURL}/v1/requests`, {
    method: "POST",
    headers: authorizedHeaders({ "Content-Type": "application/json" }),
    body: JSON.stringify({ itemId: "1234" }),
  });
  assert.equal((await handoff.json()).request.available, false);
});

test("encodes each warning once while building a large bounded manifest", () => {
  const warningCount = 5_000;
  let serializationCount = 0;
  const warnings = Array.from({ length: warningCount }, (_, index) => ({
    toJSON() {
      serializationCount += 1;
      return {
        code: "ITEM_REJECTED",
        itemId: String(index + 1),
        message: "An installed Workshop item was rejected safely.",
      };
    },
  }));

  const { body } = buildBoundedManifest(
    { items: [], warnings },
    "2026-08-13T00:00:00.000Z",
    MAX_ENCODED_MANIFEST_BYTES,
  );
  assert.equal(body.warnings.length, warningCount);
  assert.equal(serializationCount, warningCount * 2);
  assert.equal(
    Buffer.byteLength(`${JSON.stringify(body)}\n`, "utf8") <= MAX_ENCODED_MANIFEST_BYTES,
    true,
  );
});

test("queues Workshop IDs and reports when Steam has completed them", async (t) => {
  const { baseURL, requestFile, steamRoot } = await startFixtureServer(t);
  const endpoint = `${baseURL}/v1/requests`;

  const unauthorized = await fetch(endpoint, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ itemId: "5678" }),
  });
  assert.equal(unauthorized.status, 401);

  const created = await fetch(endpoint, {
    method: "POST",
    headers: authorizedHeaders({ "Content-Type": "application/json; charset=utf-8" }),
    body: JSON.stringify({ itemId: "5678" }),
  });
  assert.equal(created.status, 201);
  assert.deepEqual(await created.json(), {
    protocolVersion: 1,
    appId: "431960",
    created: true,
    request: {
      itemId: "5678",
      available: false,
      workshopURL: "https://steamcommunity.com/sharedfiles/filedetails/?id=5678",
    },
  });

  const duplicate = await fetch(endpoint, {
    method: "POST",
    headers: authorizedHeaders({ "Content-Type": "application/json" }),
    body: JSON.stringify({ itemId: "5678" }),
  });
  assert.equal(duplicate.status, 200);
  assert.equal((await duplicate.json()).created, false);

  const persisted = JSON.parse(await readFile(requestFile, "utf8"));
  assert.deepEqual(persisted, { version: 1, itemIds: ["5678"] });
  if (process.platform !== "win32") {
    assert.equal((await stat(requestFile)).mode & 0o777, 0o600);
  }

  await addWorkshopItem(steamRoot, "5678");
  const listed = await fetch(endpoint, { headers: authorizedHeaders() });
  assert.equal(listed.status, 200);
  const listing = await listed.json();
  assert.equal(listing.requestCount, 1);
  assert.deepEqual(listing.requests, [{
    itemId: "5678",
    available: true,
    workshopURL: "https://steamcommunity.com/sharedfiles/filedetails/?id=5678",
  }]);

  const head = await fetch(endpoint, { method: "HEAD", headers: authorizedHeaders() });
  assert.equal(head.status, 200);
  assert.equal(await head.text(), "");
});

test("bounds and validates Workshop request submissions", async (t) => {
  const { baseURL } = await startFixtureServer(t, { maxQueuedRequests: 1 });
  const endpoint = `${baseURL}/v1/requests`;
  const post = (body, headers = {}) => fetch(endpoint, {
    method: "POST",
    headers: authorizedHeaders(headers),
    body,
  });

  assert.equal((await post(
    JSON.stringify({ itemId: 1234 }),
    { "Content-Type": "application/json" },
  )).status, 400);
  assert.equal((await post(
    JSON.stringify({ itemId: "1234", steamPassword: "never accept this" }),
    { "Content-Type": "application/json" },
  )).status, 400);
  assert.equal((await post(JSON.stringify({ itemId: "1234" }))).status, 415);
  assert.equal((await post(
    JSON.stringify({ itemId: "1" }).padEnd(2048, " "),
    { "Content-Type": "application/json" },
  )).status, 413);

  const first = await post(
    JSON.stringify({ itemId: "9999" }),
    { "Content-Type": "application/json" },
  );
  assert.equal(first.status, 201);
  const full = await post(
    JSON.stringify({ itemId: "5678" }),
    { "Content-Type": "application/json" },
  );
  assert.equal(full.status, 409);
  assert.deepEqual(await full.json(), { error: "queue_full" });

  const query = await fetch(`${endpoint}?token=not-allowed`, {
    headers: authorizedHeaders(),
  });
  assert.equal(query.status, 400);
});

test("rate-limits authenticated Workshop request submissions", async (t) => {
  let currentTime = 1_000_000;
  const { baseURL } = await startFixtureServer(t, {
    requestRateLimit: { max: 2, windowMs: 60_000 },
    now: () => currentTime,
  });
  const endpoint = `${baseURL}/v1/requests`;
  const post = (itemId) => fetch(endpoint, {
    method: "POST",
    headers: authorizedHeaders({ "Content-Type": "application/json" }),
    body: JSON.stringify({ itemId }),
  });

  assert.equal((await post("8001")).status, 201);
  assert.equal((await post("8002")).status, 201);
  const limited = await post("8003");
  assert.equal(limited.status, 429);
  assert.equal(limited.headers.get("retry-after"), "60");

  currentTime += 60_000;
  assert.equal((await post("8003")).status, 201);
});

test("prunes completed entries when a bounded request queue needs room", async (t) => {
  const { baseURL, requestFile } = await startFixtureServer(t, { maxQueuedRequests: 2 });
  const endpoint = `${baseURL}/v1/requests`;
  const post = async (itemId) => fetch(endpoint, {
    method: "POST",
    headers: authorizedHeaders({ "Content-Type": "application/json" }),
    body: JSON.stringify({ itemId }),
  });

  const available = await post("1234");
  assert.equal(available.status, 201);
  const availablePayload = await available.json();
  assert.equal(availablePayload.request.available, true);
  assert.equal((await post("9001")).status, 201);
  assert.equal((await post("9002")).status, 201);

  const listing = await (await fetch(endpoint, { headers: authorizedHeaders() })).json();
  assert.deepEqual(listing.requests.map((request) => request.itemId), ["9001", "9002"]);
  assert.deepEqual(JSON.parse(await readFile(requestFile, "utf8")), {
    version: 1,
    itemIds: ["9001", "9002"],
  });
});

test("downloads files, supports ranges, HEAD, and conditional requests", async (t) => {
  const { baseURL } = await startFixtureServer(t);
  const url = `${baseURL}/v1/items/1234/files/index.html`;
  const full = await fetch(url, { headers: authorizedHeaders() });
  assert.equal(full.status, 200);
  assert.equal(await full.text(), "<h1>Wallpaper</h1>");
  assert.equal(full.headers.get("accept-ranges"), "bytes");
  const etag = full.headers.get("etag");

  const partial = await fetch(url, {
    headers: authorizedHeaders({ Range: "bytes=0-3" }),
  });
  assert.equal(partial.status, 206);
  assert.equal(await partial.text(), "<h1>");
  assert.equal(partial.headers.get("content-range"), "bytes 0-3/18");

  const head = await fetch(url, { method: "HEAD", headers: authorizedHeaders() });
  assert.equal(head.status, 200);
  assert.equal(await head.text(), "");

  const unchanged = await fetch(url, {
    headers: authorizedHeaders({ "If-None-Match": etag }),
  });
  assert.equal(unchanged.status, 304);
});

test("rejects a regular-file swap between pathname validation and open", async (t) => {
  let swapValidatedPath = async () => {};
  const { baseURL, temporaryRoot } = await startFixtureServer(t, {
    beforeDownloadOpen: (context) => swapValidatedPath(context),
  });
  const replacement = path.join(temporaryRoot, "replacement.html");
  await writeFile(replacement, "outside replacement must never be streamed");
  let didSwap = false;
  swapValidatedPath = async ({ absolutePath }) => {
    didSwap = true;
    await rm(absolutePath);
    await rename(replacement, absolutePath);
  };

  const response = await fetch(`${baseURL}/v1/items/1234/files/index.html`, {
    headers: authorizedHeaders(),
  });
  assert.equal(didSwap, true);
  assert.equal(response.status, 403);
  assert.deepEqual(await response.json(), { error: "unsafe_path" });
});

test("rejects traversal, encoded separators, and post-scan symlinks", async (t) => {
  const { baseURL, temporaryRoot, itemRoot } = await startFixtureServer(t);
  for (const unsafePath of [
    "%2e%2e/project.json",
    "assets/%2e%2e/project.json",
    "assets%2fdata.bin",
    "assets%5cdata.bin",
    "%00",
  ]) {
    const response = await rawRequest(
      baseURL,
      `/v1/items/1234/files/${unsafePath}`,
    );
    assert.equal(response.status, 400, unsafePath);
  }

  // NTFS alternate data stream syntax must not turn an unlisted path into a
  // downloadable one, even if Windows accepts it as a filesystem path.
  const alternateStream = await rawRequest(
    baseURL,
    "/v1/items/1234/files/index.html%3A%24DATA",
  );
  assert.equal(alternateStream.status, 404);

  const secret = path.join(temporaryRoot, "outside.txt");
  await writeFile(secret, "secret");
  const link = path.join(itemRoot, "index.html");
  await rm(link);
  try {
    await symlink(secret, link);
  } catch (error) {
    if (error?.code === "EPERM") {
      t.skip("Creating symlinks requires additional privileges on this Windows host");
      return;
    }
    throw error;
  }
  t.after(() => rm(link, { force: true }));
  const linked = await fetch(`${baseURL}/v1/items/1234/files/index.html`, {
    headers: authorizedHeaders(),
  });
  assert.equal(linked.status, 403);
  assert.deepEqual(await linked.json(), { error: "unsafe_path" });
});
