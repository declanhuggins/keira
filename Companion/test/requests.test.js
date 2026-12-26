import assert from "node:assert/strict";
import { mkdir, stat, symlink, writeFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";

import {
  canonicalWorkshopURL,
  defaultRequestFilePath,
  MAX_REQUEST_FILE_BYTES,
  RequestStoreError,
  validateWorkshopItemId,
  WorkshopRequestStore,
} from "../src/requests.js";
import { makeFixture } from "./fixture.js";

test("validates bounded unsigned Workshop IDs and builds canonical URLs", () => {
  assert.equal(validateWorkshopItemId("18446744073709551615"), "18446744073709551615");
  assert.equal(
    canonicalWorkshopURL("1234"),
    "https://steamcommunity.com/sharedfiles/filedetails/?id=1234",
  );
  for (const invalid of [1234, "", "0", "01", "-1", "1/2", "18446744073709551616"]) {
    assert.throws(
      () => validateWorkshopItemId(invalid),
      (error) => error instanceof RequestStoreError && error.code === "INVALID_ITEM_ID",
    );
  }
});

test("uses the companion state directory for the default request file", async (t) => {
  const { temporaryRoot } = await makeFixture(t);
  const state = path.join(temporaryRoot, "state");
  assert.equal(
    defaultRequestFilePath({ LOCALAPPDATA: state }, temporaryRoot),
    path.join(state, "Keira Companion", "requests.json"),
  );
  assert.equal(
    defaultRequestFilePath({}, temporaryRoot),
    path.join(temporaryRoot, ".keira-companion", "Keira Companion", "requests.json"),
  );
});

test("persists a bounded queue privately and reloads it deterministically", async (t) => {
  const { temporaryRoot } = await makeFixture(t);
  const requestFile = path.join(temporaryRoot, "state", "requests.json");
  const store = new WorkshopRequestStore({ requestFile, maxRequests: 2 });

  assert.deepEqual(await store.list(), []);
  assert.deepEqual(await store.add("9001"), {
    created: true,
    itemIds: ["9001"],
  });
  assert.deepEqual(await store.add("9001"), {
    created: false,
    itemIds: ["9001"],
  });
  assert.deepEqual(await store.add("9002"), {
    created: true,
    itemIds: ["9001", "9002"],
  });
  await assert.rejects(
    store.add("9003"),
    (error) => error instanceof RequestStoreError && error.code === "QUEUE_FULL",
  );

  const reloaded = new WorkshopRequestStore({ requestFile });
  assert.deepEqual(await reloaded.list(), ["9001", "9002"]);
  assert.deepEqual(await store.add("9003", { prunableItemIds: new Set(["9001"]) }), {
    created: true,
    itemIds: ["9002", "9003"],
  });
  assert.deepEqual(await reloaded.list(), ["9002", "9003"]);
  if (process.platform !== "win32") {
    assert.equal((await stat(requestFile)).mode & 0o777, 0o600);
  }
});

test("merges updates from concurrent request-store instances", async (t) => {
  const { temporaryRoot } = await makeFixture(t);
  const requestFile = path.join(temporaryRoot, "state", "requests.json");
  const firstStore = new WorkshopRequestStore({ requestFile });
  const secondStore = new WorkshopRequestStore({ requestFile });

  await Promise.all([
    firstStore.add("7001"),
    secondStore.add("7002"),
  ]);
  assert.deepEqual(
    (await new WorkshopRequestStore({ requestFile }).list()).sort(),
    ["7001", "7002"],
  );
});

test("rejects a linked request-file path", async (t) => {
  const { temporaryRoot } = await makeFixture(t);
  const stateDirectory = path.join(temporaryRoot, "state");
  const outsideFile = path.join(temporaryRoot, "outside.json");
  const linkedFile = path.join(stateDirectory, "requests.json");
  await mkdir(stateDirectory, { recursive: true });
  await writeFile(outsideFile, JSON.stringify({ version: 1, itemIds: [] }));
  try {
    await symlink(outsideFile, linkedFile);
  } catch (error) {
    if (error?.code === "EPERM") {
      t.skip("Creating symlinks requires additional privileges on this Windows host");
      return;
    }
    throw error;
  }
  await assert.rejects(
    new WorkshopRequestStore({ requestFile: linkedFile }).list(),
    (error) => error instanceof RequestStoreError && error.code === "UNSAFE_PATH",
  );
});

test("rejects oversized state and overlong request-file paths", async (t) => {
  const { temporaryRoot } = await makeFixture(t);
  const stateDirectory = path.join(temporaryRoot, "state");
  await mkdir(stateDirectory, { recursive: true });
  const oversizedFile = path.join(stateDirectory, "oversized.json");
  await writeFile(oversizedFile, "x".repeat(MAX_REQUEST_FILE_BYTES + 1));
  await assert.rejects(
    new WorkshopRequestStore({ requestFile: oversizedFile }).list(),
    (error) => error instanceof RequestStoreError && error.code === "STATE_TOO_LARGE",
  );
  assert.throws(
    () => new WorkshopRequestStore({ requestFile: "x".repeat(4097) }),
    (error) => error instanceof RequestStoreError && error.code === "UNSAFE_PATH",
  );
});
