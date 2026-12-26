import { mkdtemp, mkdir, rm, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";

export async function makeFixture(t) {
  const temporaryRoot = await mkdtemp(path.join(os.tmpdir(), "keira-companion-"));
  t.after(() => rm(temporaryRoot, { recursive: true, force: true }));
  const steamRoot = path.join(temporaryRoot, "Steam");
  const secondLibrary = path.join(temporaryRoot, "Library Two");
  await mkdir(path.join(steamRoot, "steamapps"), { recursive: true });
  await mkdir(path.join(secondLibrary, "steamapps"), { recursive: true });
  const escapedSecondLibrary = secondLibrary.replaceAll("\\", "\\\\");
  await writeFile(path.join(steamRoot, "steamapps", "libraryfolders.vdf"), `
    "libraryfolders"
    {
      "0" { "path" "${steamRoot.replaceAll("\\", "\\\\")}" }
      "1" { "path" "${escapedSecondLibrary}" "apps" { "431960" "123" } }
    }
  `);
  return { temporaryRoot, steamRoot, secondLibrary };
}

export async function addWorkshopItem(library, id, project = {}) {
  const root = path.join(library, "steamapps", "workshop", "content", "431960", id);
  await mkdir(path.join(root, "assets"), { recursive: true });
  await writeFile(path.join(root, "project.json"), JSON.stringify({
    title: "Test Wallpaper",
    description: "Fixture description",
    type: "web",
    file: "index.html",
    contentrating: "everyone",
    ...project,
  }));
  await writeFile(path.join(root, "index.html"), "<h1>Wallpaper</h1>");
  await writeFile(path.join(root, "assets", "data.bin"), Buffer.from([1, 2, 3]));
  await mkdir(path.join(library, "steamapps", "workshop"), { recursive: true });
  await writeFile(path.join(library, "steamapps", "workshop", "appworkshop_431960.acf"), `
    "AppWorkshop"
    {
      "appid" "431960"
      "NeedsUpdate" "0"
      "NeedsDownload" "0"
      "WorkshopItemsInstalled"
      {
        "${id}" { "manifest" "9007199254740997" "size" "100" "timeupdated" "1710000000" }
      }
      "WorkshopItemDetails"
      {
        "${id}" { "manifest" "9007199254740997" "timeupdated" "1710000000" }
      }
    }
  `);
  return root;
}
