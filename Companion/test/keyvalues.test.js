import assert from "node:assert/strict";
import test from "node:test";

import {
  KeyValuesLimitError,
  KeyValuesSyntaxError,
  parseKeyValues,
} from "../src/keyvalues.js";
import { parseInstalledWorkshopItems } from "../src/steam.js";

test("parses nested Steam KeyValues, comments, and Windows path escapes", () => {
  const parsed = parseKeyValues(`
    // Steam library metadata
    "libraryfolders"
    {
      "0" { "path" "C:\\\\Program Files (x86)\\\\Steam" }
      /* another disk */
      "1" "D:\\\\SteamLibrary"
    }
  `);

  assert.equal(parsed.libraryfolders["0"].path, "C:\\Program Files (x86)\\Steam");
  assert.equal(parsed.libraryfolders["1"], "D:\\SteamLibrary");
  assert.equal(Object.getPrototypeOf(parsed), null);
});

test("keeps prototype-looking keys as data", () => {
  const parsed = parseKeyValues('"__proto__" "safe" "constructor" "also safe"');
  assert.equal(parsed.__proto__, "safe");
  assert.equal(parsed.constructor, "also safe");
  assert.equal(Object.getPrototypeOf(parsed), null);
});

test("rejects malformed input", () => {
  assert.throws(() => parseKeyValues('"root" { "key" "value"'), KeyValuesSyntaxError);
  assert.throws(() => parseKeyValues('"key" "unterminated'), KeyValuesSyntaxError);
});

test("bounds KeyValues source bytes, nesting depth, and total entries", () => {
  assert.throws(
    () => parseKeyValues('"key" "0123456789"', { maximumSourceBytes: 8 }),
    KeyValuesLimitError,
  );
  assert.throws(
    () => parseKeyValues('"a" { "b" { "c" { "value" "1" } } }', {
      maximumNestingDepth: 2,
    }),
    KeyValuesLimitError,
  );
  assert.throws(
    () => parseKeyValues('"a" "1" "b" "2" "c" "3"', { maximumEntries: 2 }),
    KeyValuesLimitError,
  );
});

test("extracts installed Wallpaper Engine items without coercing 64-bit IDs", () => {
  const items = parseInstalledWorkshopItems(`
    "AppWorkshop"
    {
      "appid" "431960"
      "NeedsUpdate" "0"
      "NeedsDownload" "0"
      "WorkshopItemsInstalled"
      {
        "3333333333333333333"
        {
          "manifest" "18446744073709551615"
          "size" "42"
          "timeupdated" "1710000000"
        }
      }
      "WorkshopItemDetails"
      {
        "3333333333333333333"
        {
          "manifest" "18446744073709551615"
          "timeupdated" "1710000000"
        }
      }
    }
  `);
  assert.deepEqual(items, [{
    id: "3333333333333333333",
    manifestId: "18446744073709551615",
    timeUpdated: "1710000000",
    declaredSizeBytes: "42",
  }]);
});

test("correlates a large installed-item catalog in a single numeric-ID pass", () => {
  const itemCount = 5_000;
  const installed = [];
  const details = [];
  for (let index = 0; index < itemCount; index += 1) {
    const id = String(1_000_000 + index);
    const manifest = String(9_000_000 + index);
    installed.push(
      `"${id}" { "manifest" "${manifest}" "size" "42" "timeupdated" "1710000000" }`,
    );
    details.push(
      `"${id}" { "latest_manifest" "${manifest}" "timeupdated" "1710000000" }`,
    );
  }
  const items = parseInstalledWorkshopItems(`
    "AppWorkshop"
    {
      "appid" "431960"
      "NeedsUpdate" "0"
      "NeedsDownload" "0"
      "WorkshopItemsInstalled" { ${installed.join("\n")} }
      "WorkshopItemDetails" { ${details.join("\n")} }
    }
  `);

  assert.equal(items.length, itemCount);
  assert.equal(items[0].id, "1000000");
  assert.equal(items.at(-1).id, String(1_000_000 + itemCount - 1));
});
