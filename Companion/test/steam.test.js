import assert from "node:assert/strict";
import { mkdir, readFile, realpath, rename, rm, symlink, writeFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";

import {
  discoverSteamLibraries,
  locateSteamRoot,
  MAX_LIBRARY_FOLDERS_BYTES,
  MAX_PROJECT_METADATA_BYTES,
  MAX_PUBLIC_DESCRIPTION_BYTES,
  MAX_PUBLIC_TITLE_BYTES,
  MAX_WORKSHOP_STATE_BYTES,
  scanWorkshopLibrary,
} from "../src/steam.js";
import { addWorkshopItem, makeFixture } from "./fixture.js";

test("locates an explicit Steam root and follows libraryfolders.vdf", async (t) => {
  const { steamRoot, secondLibrary } = await makeFixture(t);
  assert.equal(await locateSteamRoot(steamRoot), await realpath(steamRoot));
  assert.deepEqual(await discoverSteamLibraries(steamRoot), [
    await realpath(steamRoot),
    await realpath(secondLibrary),
  ]);
});

test("auto-detects the standard macOS Steam root", async (t) => {
  const { temporaryRoot } = await makeFixture(t);
  const homeDirectory = path.join(temporaryRoot, "mac-home");
  const steamRoot = path.join(homeDirectory, "Library", "Application Support", "Steam");
  await mkdir(path.join(steamRoot, "steamapps"), { recursive: true });

  assert.equal(
    await locateSteamRoot(undefined, {}, "darwin", homeDirectory),
    await realpath(steamRoot),
  );
});

test("bounds Steam library-folder and Workshop state reads before allocation", async (t) => {
  const libraryFixture = await makeFixture(t);
  await writeFile(
    path.join(libraryFixture.steamRoot, "steamapps", "libraryfolders.vdf"),
    Buffer.alloc(MAX_LIBRARY_FOLDERS_BYTES + 1, 0x20),
  );
  await assert.rejects(discoverSteamLibraries(libraryFixture.steamRoot));

  const workshopFixture = await makeFixture(t);
  await addWorkshopItem(workshopFixture.steamRoot, "1234");
  await writeFile(
    path.join(
      workshopFixture.steamRoot,
      "steamapps", "workshop", "appworkshop_431960.acf",
    ),
    Buffer.alloc(MAX_WORKSHOP_STATE_BYTES + 1, 0x20),
  );
  const scan = await scanWorkshopLibrary(workshopFixture.steamRoot);
  assert.deepEqual(scan.items, []);
  assert.equal(scan.warnings[0].code, "MANIFEST_REJECTED");
});

test("caps scan warnings and reports that additional warnings were omitted", async (t) => {
  const { steamRoot } = await makeFixture(t);
  const ids = Array.from({ length: 20 }, (_, index) => String(5_000 + index));
  const installed = ids.map((id) =>
    `"${id}" { "manifest" "${id}1" "size" "1" "timeupdated" "1710000000" }`);
  const details = ids.map((id) =>
    `"${id}" { "manifest" "${id}1" "timeupdated" "1710000000" }`);
  await mkdir(path.join(steamRoot, "steamapps", "workshop"), { recursive: true });
  await writeFile(
    path.join(steamRoot, "steamapps", "workshop", "appworkshop_431960.acf"),
    `
      "AppWorkshop"
      {
        "appid" "431960"
        "NeedsUpdate" "0"
        "NeedsDownload" "0"
        "WorkshopItemsInstalled" { ${installed.join("\n")} }
        "WorkshopItemDetails" { ${details.join("\n")} }
      }
    `,
  );

  const scan = await scanWorkshopLibrary(steamRoot, { maximumWarnings: 3 });
  assert.equal(scan.warnings.length, 3);
  assert.equal(scan.warnings[0].code, "CONTENT_MISSING");
  assert.equal(scan.warnings[1].code, "CONTENT_MISSING");
  assert.equal(scan.warnings[2].code, "SCAN_WARNINGS_OMITTED");
});

test("advertises only ACF-installed items and returns portable file paths", async (t) => {
  const { steamRoot, secondLibrary } = await makeFixture(t);
  await addWorkshopItem(secondLibrary, "1234567890");
  const unlisted = path.join(
    secondLibrary,
    "steamapps", "workshop", "content", "431960", "9999999999",
  );
  await mkdir(unlisted, { recursive: true });
  await writeFile(path.join(unlisted, "project.json"), "{}");

  const scan = await scanWorkshopLibrary(steamRoot);
  assert.equal(scan.warnings.length, 0);
  assert.equal(scan.items.length, 1);
  assert.equal(scan.items[0].id, "1234567890");
  assert.equal(scan.items[0].title, "Test Wallpaper");
  assert.equal(scan.items[0].contentRating, "everyone");
  assert.deepEqual(scan.items[0].files.map((file) => file.path), [
    "assets/data.bin",
    "index.html",
    "project.json",
  ]);
  assert.equal(scan.items[0].sizeBytes > 3, true);
});

test("normalizes bounded project content ratings and fails closed", async (t) => {
  const questionableFixture = await makeFixture(t);
  await addWorkshopItem(questionableFixture.steamRoot, "1234", {
    contentrating: " Questionable ",
  });
  const questionable = await scanWorkshopLibrary(questionableFixture.steamRoot);
  assert.equal(questionable.items[0].contentRating, "questionable");

  const invalidFixture = await makeFixture(t);
  await addWorkshopItem(invalidFixture.steamRoot, "5678", {
    contentrating: "x".repeat(33),
  });
  const invalid = await scanWorkshopLibrary(invalidFixture.steamRoot);
  assert.equal(invalid.items[0].contentRating, "mature");

  const missingFixture = await makeFixture(t);
  await addWorkshopItem(missingFixture.steamRoot, "9012", { contentrating: undefined });
  const missing = await scanWorkshopLibrary(missingFixture.steamRoot);
  assert.equal(missing.items[0].contentRating, "mature");
});

test("normalizes and byte-bounds public project title and description", async (t) => {
  const { steamRoot } = await makeFixture(t);
  await addWorkshopItem(steamRoot, "1234", {
    title: `  CAFE\u0301\n${"T".repeat(1_000)}  `,
    description: ` First\tline \n ${"界".repeat(2_000)} `,
  });
  const scan = await scanWorkshopLibrary(steamRoot);
  const item = scan.items[0];

  assert.equal(item.title.startsWith("CAFÉ T"), true);
  assert.equal(item.title.includes("\n"), false);
  assert.equal(Buffer.byteLength(item.title, "utf8") <= MAX_PUBLIC_TITLE_BYTES, true);
  assert.equal(item.description.startsWith("First line 界"), true);
  assert.equal(item.description.includes("\n"), false);
  assert.equal(
    Buffer.byteLength(item.description, "utf8") <= MAX_PUBLIC_DESCRIPTION_BYTES,
    true,
  );
});

test("rejects project metadata swapped after its exact enumeration snapshot", async (t) => {
  const { temporaryRoot, steamRoot } = await makeFixture(t);
  await addWorkshopItem(steamRoot, "1234");
  const replacement = path.join(temporaryRoot, "oversized-project.json");
  await writeFile(replacement, Buffer.alloc(MAX_PROJECT_METADATA_BYTES + 1, 0x20));
  let didSwap = false;

  const scan = await scanWorkshopLibrary(steamRoot, {
    beforeProjectMetadataOpen: async ({ absolutePath }) => {
      didSwap = true;
      await rm(absolutePath);
      await rename(replacement, absolutePath);
    },
  });
  assert.equal(didSwap, true);
  assert.deepEqual(scan.items, []);
  assert.equal(scan.warnings[0].code, "ITEM_REJECTED");
  assert.equal(scan.warnings[0].itemId, "1234");
});

test("does not advertise an item while Steam reports a pending download", async (t) => {
  const { steamRoot } = await makeFixture(t);
  await addWorkshopItem(steamRoot, "1234");
  const manifestPath = path.join(
    steamRoot, "steamapps", "workshop", "appworkshop_431960.acf",
  );
  const source = await readFile(manifestPath, "utf8");
  await writeFile(manifestPath, source.replace('"NeedsDownload" "0"', '"NeedsDownload" "1"'));

  const scan = await scanWorkshopLibrary(steamRoot);
  assert.equal(scan.items.length, 0);
});

test("does not advertise an installed item whose latest manifest differs", async (t) => {
  const { steamRoot } = await makeFixture(t);
  await addWorkshopItem(steamRoot, "1234");
  const manifestPath = path.join(
    steamRoot, "steamapps", "workshop", "appworkshop_431960.acf",
  );
  const source = await readFile(manifestPath, "utf8");
  await writeFile(
    manifestPath,
    source.replace(
      '"1234" { "manifest" "9007199254740997" "timeupdated" "1710000000" }',
      '"1234" { "manifest" "9007199254740998" "timeupdated" "1710000001" }',
    ),
  );

  const scan = await scanWorkshopLibrary(steamRoot);
  assert.equal(scan.items.length, 0);
});

test("rejects an item that collides with the reserved iOS sync marker", async (t) => {
  const { steamRoot } = await makeFixture(t);
  const itemRoot = await addWorkshopItem(steamRoot, "1234");
  await writeFile(path.join(itemRoot, ".keira-ios-sync.json"), "untrusted marker");

  const scan = await scanWorkshopLibrary(steamRoot);
  assert.equal(scan.items.length, 0);
  assert.equal(scan.warnings[0].code, "ITEM_REJECTED");
  assert.equal(scan.warnings[0].itemId, "1234");
});

test("rejects an installed item containing a symbolic link", async (t) => {
  const { temporaryRoot, steamRoot } = await makeFixture(t);
  const itemRoot = await addWorkshopItem(steamRoot, "1234");
  const secret = path.join(temporaryRoot, "secret.txt");
  await writeFile(secret, "not workshop content");
  try {
    await symlink(secret, path.join(itemRoot, "leak.txt"));
  } catch (error) {
    if (error?.code === "EPERM") {
      t.skip("Creating symlinks requires additional privileges on this Windows host");
      return;
    }
    throw error;
  }

  const scan = await scanWorkshopLibrary(steamRoot);
  assert.equal(scan.items.length, 0);
  assert.equal(scan.warnings[0].code, "ITEM_REJECTED");
  assert.equal(scan.warnings[0].itemId, "1234");
});

test("rejects a symbolic link in an installed item's ancestor path", async (t) => {
  const { temporaryRoot, steamRoot } = await makeFixture(t);
  await addWorkshopItem(steamRoot, "5678");
  const appContent = path.join(
    steamRoot,
    "steamapps", "workshop", "content", "431960",
  );
  const relocatedContent = path.join(temporaryRoot, "relocated-content");
  await rename(appContent, relocatedContent);
  try {
    await symlink(
      relocatedContent,
      appContent,
      process.platform === "win32" ? "junction" : "dir",
    );
  } catch (error) {
    if (error?.code === "EPERM") {
      t.skip("Creating links requires additional privileges on this Windows host");
      return;
    }
    throw error;
  }

  const scan = await scanWorkshopLibrary(steamRoot);
  assert.equal(scan.items.length, 0);
  assert.equal(scan.warnings[0].code, "ITEM_REJECTED");
  assert.equal(scan.warnings[0].itemId, "5678");
});
