import assert from "node:assert/strict";
import { mkdir, writeFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";

import {
  enumerateRegularFiles,
  FileDigestCache,
  MAX_PORTABLE_DOWNLOAD_PATH_BYTES,
  MAX_PORTABLE_PATH_BYTES,
  MAX_PORTABLE_SEGMENT_BYTES,
  UnsafeFilesystemEntryError,
  validatePortableRelativePath,
} from "../src/files.js";
import { addWorkshopItem, makeFixture } from "./fixture.js";

test("hashes each exact regular-file snapshot with lowercase SHA-256", async (t) => {
  const { steamRoot } = await makeFixture(t);
  const itemRoot = await addWorkshopItem(steamRoot, "1234");
  const files = await enumerateRegularFiles(itemRoot);

  assert.equal(
    files.find((file) => file.path === "assets/data.bin").sha256,
    "039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81",
  );
  assert.equal(
    files.find((file) => file.path === "index.html").sha256,
    "6e1db618a558fc57402ac36b4657fbae161a4fb5cb4f8f2d106c3c644aa02e8c",
  );
  assert.equal(files.every((file) => /^[0-9a-f]{64}$/u.test(file.sha256)), true);
});

test("caches unchanged digests by robust file identity with a bounded LRU", async (t) => {
  const { steamRoot } = await makeFixture(t);
  const itemRoot = await addWorkshopItem(steamRoot, "1234");
  const digestCache = new FileDigestCache(3);

  const first = await enumerateRegularFiles(itemRoot, { digestCache });
  assert.equal(digestCache.hitCount, 0);
  assert.equal(digestCache.missCount, 3);
  assert.equal(digestCache.size, 3);

  const second = await enumerateRegularFiles(itemRoot, { digestCache });
  assert.deepEqual(second, first);
  assert.equal(digestCache.hitCount, 3);
  assert.equal(digestCache.missCount, 3);

  await writeFile(path.join(itemRoot, "index.html"), "<h1>Changed wallpaper</h1>");
  const third = await enumerateRegularFiles(itemRoot, { digestCache });
  assert.notEqual(
    third.find((file) => file.path === "index.html").sha256,
    first.find((file) => file.path === "index.html").sha256,
  );
  assert.equal(digestCache.hitCount, 5);
  assert.equal(digestCache.missCount, 4);
  assert.equal(digestCache.size, 3);

  const smallerCache = new FileDigestCache(2);
  await enumerateRegularFiles(itemRoot, { digestCache: smallerCache });
  assert.equal(smallerCache.size, 2);
});

test("rejects paths outside the iOS portable acceptance set", () => {
  for (const segments of [
    ["bad:name.png"],
    [".keira-ios-sync.json"],
    ["x".repeat(MAX_PORTABLE_SEGMENT_BYTES + 1)],
    Array.from(
      { length: Math.ceil(MAX_PORTABLE_PATH_BYTES / 240) + 1 },
      (_, index) => `${String(index).padStart(3, "0")}-${"x".repeat(236)}`,
    ),
    Array.from(
      { length: Math.ceil(MAX_PORTABLE_DOWNLOAD_PATH_BYTES / (80 * 9)) + 1 },
      () => "界".repeat(80),
    ),
  ]) {
    assert.throws(
      () => validatePortableRelativePath(segments),
      (error) => error instanceof UnsafeFilesystemEntryError && error.code === "UNSAFE_PATH",
    );
  }
});

test("uses case-insensitive NFC keys for portable path collisions", () => {
  const composed = validatePortableRelativePath(["Art", "CAFÉ.PNG"]);
  const decomposed = validatePortableRelativePath(["art", "cafe\u0301.png"]);
  assert.equal(composed.collisionKey, decomposed.collisionKey);
});

test("enforces file-count, per-file, and total item limits before hashing", async (t) => {
  const { steamRoot } = await makeFixture(t);
  const itemRoot = await addWorkshopItem(steamRoot, "1234");

  await assert.rejects(
    enumerateRegularFiles(itemRoot, { maximumFileCount: 2 }),
    (error) => error instanceof UnsafeFilesystemEntryError,
  );
  await assert.rejects(
    enumerateRegularFiles(itemRoot, { maximumFileBytes: 17 }),
    (error) => error instanceof UnsafeFilesystemEntryError,
  );
  await assert.rejects(
    enumerateRegularFiles(itemRoot, { maximumItemBytes: 20 }),
    (error) => error instanceof UnsafeFilesystemEntryError,
  );
});

test("bounds directory entries and nesting before recursive descent", async (t) => {
  const { temporaryRoot } = await makeFixture(t);

  const entryRoot = path.join(temporaryRoot, "entry-root");
  await mkdir(entryRoot);
  await Promise.all(["a", "b", "c"].map((name) =>
    writeFile(path.join(entryRoot, name), name)));
  await assert.rejects(
    enumerateRegularFiles(entryRoot, { maximumEntryCount: 2 }),
    /too many entries/u,
  );

  const depthRoot = path.join(temporaryRoot, "depth-root");
  await mkdir(path.join(depthRoot, "one", "two"), { recursive: true });
  await writeFile(path.join(depthRoot, "one", "two", "file.txt"), "bounded");
  await assert.rejects(
    enumerateRegularFiles(depthRoot, { maximumDirectoryDepth: 1 }),
    /nesting is too deep/u,
  );

  const reservedRoot = path.join(temporaryRoot, "reserved-root");
  await mkdir(path.join(reservedRoot, ".keira-ios-sync.json"), { recursive: true });
  await assert.rejects(
    enumerateRegularFiles(reservedRoot),
    (error) => error instanceof UnsafeFilesystemEntryError && error.code === "UNSAFE_PATH",
  );
});
