import { createHash } from "node:crypto";
import { realpath, stat } from "node:fs/promises";
import os from "node:os";
import path from "node:path";

import {
  enumerateRegularFiles,
  readBoundedRegularFile,
  readEnumeratedRegularFile,
  UnsafeFilesystemEntryError,
} from "./files.js";
import { parseKeyValues } from "./keyvalues.js";

export const WALLPAPER_ENGINE_APP_ID = "431960";
export const MAX_PUBLIC_CONTENT_RATING_BYTES = 32;
export const MAX_PUBLIC_TITLE_BYTES = 512;
export const MAX_PUBLIC_DESCRIPTION_BYTES = 4 * 1024;
export const MAX_LIBRARY_FOLDERS_BYTES = 4 * 1024 * 1024;
export const MAX_WORKSHOP_STATE_BYTES = 16 * 1024 * 1024;
export const MAX_PROJECT_METADATA_BYTES = 4 * 1024 * 1024;
export const MAX_SCAN_WARNING_COUNT = 10_000;

const SCAN_WARNINGS_OMITTED_WARNING = Object.freeze({
  code: "SCAN_WARNINGS_OMITTED",
  message: "Additional catalog warnings were omitted because the scan warning limit was reached.",
});

function valueForKey(object, wantedKey) {
  if (!object || typeof object !== "object" || Array.isArray(object)) return undefined;
  const wanted = wantedKey.toLowerCase();
  const entry = Object.entries(object).find(([key]) => key.toLowerCase() === wanted);
  return entry?.[1];
}

function normalizedPublicText(value, maximumBytes) {
  if (typeof value !== "string") return undefined;
  const normalized = value
    .normalize("NFC")
    .replace(/[\u0000-\u001f\u007f]+/gu, " ")
    .replace(/\s+/gu, " ")
    .trim();
  if (!normalized) return undefined;

  let byteCount = 0;
  let bounded = "";
  for (const character of normalized) {
    const characterBytes = Buffer.byteLength(character, "utf8");
    if (byteCount + characterBytes > maximumBytes) break;
    bounded += character;
    byteCount += characterBytes;
  }
  return bounded.trimEnd() || undefined;
}

async function isDirectory(candidate) {
  try {
    return (await stat(candidate)).isDirectory();
  } catch (error) {
    if (error?.code === "ENOENT" || error?.code === "ENOTDIR") return false;
    throw error;
  }
}

export function commonWindowsSteamRoots(environment = process.env) {
  const roots = [
    environment.STEAM_ROOT,
    environment.SteamPath,
    environment.STEAMPATH,
    environment["ProgramFiles(x86)"] && path.join(environment["ProgramFiles(x86)"], "Steam"),
    environment.ProgramFiles && path.join(environment.ProgramFiles, "Steam"),
    path.join(environment.SystemDrive || "C:", "Program Files (x86)", "Steam"),
    path.join(environment.SystemDrive || "C:", "Program Files", "Steam"),
  ].filter(Boolean);

  const seen = new Set();
  return roots.filter((root) => {
    const key = path.resolve(root).toLowerCase();
    if (seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}

export function commonMacOSSteamRoots(
  environment = process.env,
  homeDirectory = environment.HOME || os.homedir(),
) {
  const roots = [
    environment.STEAM_ROOT,
    environment.SteamPath,
    environment.STEAMPATH,
    path.join(homeDirectory, "Library", "Application Support", "Steam"),
  ].filter(Boolean);

  const seen = new Set();
  return roots.filter((root) => {
    const key = path.resolve(root);
    if (seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}

export async function locateSteamRoot(
  explicitRoot,
  environment = process.env,
  platform = process.platform,
  homeDirectory = environment.HOME || os.homedir(),
) {
  const candidates = explicitRoot
    ? [explicitRoot]
    : platform === "darwin"
      ? commonMacOSSteamRoots(environment, homeDirectory)
      : commonWindowsSteamRoots(environment);
  for (const candidate of candidates) {
    const resolved = path.resolve(candidate);
    if (await isDirectory(path.join(resolved, "steamapps"))) {
      return realpath(resolved);
    }
  }

  if (explicitRoot) {
    throw new Error(`Steam root does not contain a steamapps directory: ${explicitRoot}`);
  }
  throw new Error(
    "Could not locate Steam. Pass its installation directory with --steam-root <path>.",
  );
}

export async function discoverSteamLibraries(steamRoot, { beforeLibraryFoldersOpen } = {}) {
  const primaryRoot = await locateSteamRoot(steamRoot);
  const candidates = [primaryRoot];
  const libraryFoldersPath = path.join(primaryRoot, "steamapps", "libraryfolders.vdf");

  try {
    const source = await readBoundedRegularFile(
      primaryRoot,
      ["steamapps", path.basename(libraryFoldersPath)],
      {
        trustedRoot: primaryRoot,
        maximumBytes: MAX_LIBRARY_FOLDERS_BYTES,
        beforeOpen: beforeLibraryFoldersOpen,
      },
    );
    const document = parseKeyValues(source.toString("utf8"));
    const folders = valueForKey(document, "libraryfolders") ?? document;
    for (const [key, value] of Object.entries(folders)) {
      if (!/^\d+$/u.test(key)) continue;
      const libraryPath = typeof value === "string" ? value : valueForKey(value, "path");
      if (typeof libraryPath !== "string" || libraryPath.length === 0) continue;
      candidates.push(path.isAbsolute(libraryPath)
        ? libraryPath
        : path.resolve(primaryRoot, libraryPath));
    }
  } catch (error) {
    if (error?.code !== "ENOENT") throw error;
  }

  const libraries = [];
  const seen = new Set();
  for (const candidate of candidates) {
    if (!(await isDirectory(path.join(candidate, "steamapps")))) continue;
    const canonical = await realpath(candidate);
    const key = process.platform === "win32" ? canonical.toLowerCase() : canonical;
    if (seen.has(key)) continue;
    seen.add(key);
    libraries.push(canonical);
  }
  return libraries;
}

export function parseInstalledWorkshopItems(source) {
  const document = parseKeyValues(source);
  const appWorkshop = valueForKey(document, "appworkshop") ?? document;
  const appId = valueForKey(appWorkshop, "appid");
  if (appId !== undefined && String(appId) !== WALLPAPER_ENGINE_APP_ID) {
    throw new Error(`Unexpected Workshop App ID: ${appId}`);
  }
  const needsUpdate = String(valueForKey(appWorkshop, "NeedsUpdate") ?? "1");
  const needsDownload = String(valueForKey(appWorkshop, "NeedsDownload") ?? "1");
  if (needsUpdate !== "0" || needsDownload !== "0") return [];

  const installed = valueForKey(appWorkshop, "WorkshopItemsInstalled");
  const details = valueForKey(appWorkshop, "WorkshopItemDetails");
  if (
    !installed || typeof installed !== "object" ||
    !details || typeof details !== "object"
  ) return [];

  const items = [];
  for (const [id, metadata] of Object.entries(installed)) {
    if (!/^\d+$/u.test(id) || !metadata || typeof metadata !== "object") continue;
    const detail = Object.hasOwn(details, id) ? details[id] : undefined;
    if (!detail || typeof detail !== "object") continue;
    const installedManifest = String(valueForKey(metadata, "manifest") ?? "");
    const latestManifest = String(
      valueForKey(detail, "latest_manifest") ?? valueForKey(detail, "manifest") ?? "",
    );
    if (installedManifest.length === 0 || installedManifest !== latestManifest) continue;
    items.push({
      id,
      manifestId: installedManifest,
      timeUpdated: String(
        valueForKey(metadata, "timeupdated") ?? valueForKey(detail, "timeupdated") ?? "",
      ),
      declaredSizeBytes: String(valueForKey(metadata, "size") ?? ""),
    });
  }
  return items;
}

async function readProjectMetadata(
  root,
  files,
  { trustedRoot, beforeProjectMetadataOpen } = {},
) {
  const failClosed = { contentRating: "mature" };
  const projectFile = files.find((file) => file.path === "project.json");
  if (!projectFile) return failClosed;
  if (projectFile.sizeBytes > MAX_PROJECT_METADATA_BYTES) {
    throw new UnsafeFilesystemEntryError("Project metadata exceeds its bounded read limit");
  }
  const raw = await readEnumeratedRegularFile(root, projectFile, {
    trustedRoot,
    maximumBytes: MAX_PROJECT_METADATA_BYTES,
    beforeOpen: beforeProjectMetadataOpen,
  });
  if (createHash("sha256").update(raw).digest("hex") !== projectFile.sha256) {
    throw new UnsafeFilesystemEntryError("Project metadata changed after enumeration");
  }
  try {
    const project = JSON.parse(raw.toString("utf8"));
    if (!project || typeof project !== "object" || Array.isArray(project)) return failClosed;
    const stringValue = (key) => typeof project[key] === "string" ? project[key] : undefined;
    const rawContentRating = stringValue("contentrating");
    const normalizedContentRating =
      rawContentRating !== undefined &&
      Buffer.byteLength(rawContentRating, "utf8") <= MAX_PUBLIC_CONTENT_RATING_BYTES
        ? rawContentRating.trim().toLowerCase()
        : undefined;
    return {
      title: normalizedPublicText(stringValue("title"), MAX_PUBLIC_TITLE_BYTES),
      description: normalizedPublicText(
        stringValue("description"),
        MAX_PUBLIC_DESCRIPTION_BYTES,
      ),
      type: stringValue("type"),
      contentRating: normalizedContentRating === "everyone" ||
          normalizedContentRating === "questionable"
        ? normalizedContentRating
        : "mature",
      entrypoint: stringValue("file"),
      preview: stringValue("preview"),
    };
  } catch {
    return failClosed;
  }
}

function safeWarning(error, itemId) {
  return {
    code: error?.code === "ENOENT" ? "CONTENT_MISSING" : "ITEM_REJECTED",
    itemId,
    message: error?.code === "ENOENT"
      ? "An installed Workshop item directory or file is missing."
      : "An installed Workshop item was rejected because it could not be read safely.",
  };
}

/**
 * Read only items named by Steam's official appworkshop_431960.acf state.
 * Directories merely dropped into the content folder are not advertised.
 */
export async function scanWorkshopLibrary(steamRoot, {
  digestCache,
  beforeLibraryFoldersOpen,
  beforeWorkshopManifestOpen,
  beforeProjectMetadataOpen,
  maximumWarnings = MAX_SCAN_WARNING_COUNT,
} = {}) {
  if (
    !Number.isSafeInteger(maximumWarnings) ||
    maximumWarnings < 1 ||
    maximumWarnings > MAX_SCAN_WARNING_COUNT
  ) {
    throw new RangeError(
      `maximumWarnings must be between 1 and ${MAX_SCAN_WARNING_COUNT}`,
    );
  }
  const libraries = await discoverSteamLibraries(steamRoot, { beforeLibraryFoldersOpen });
  const byId = new Map();
  const warnings = [];
  let omittedWarningCount = 0;
  const recordWarning = (warning) => {
    if (warnings.length < maximumWarnings - 1) {
      warnings.push(warning);
    } else {
      omittedWarningCount += 1;
    }
  };

  for (const library of libraries) {
    const workshopManifest = path.join(
      library,
      "steamapps",
      "workshop",
      `appworkshop_${WALLPAPER_ENGINE_APP_ID}.acf`,
    );
    let installed;
    try {
      const source = await readBoundedRegularFile(
        library,
        ["steamapps", "workshop", path.basename(workshopManifest)],
        {
          trustedRoot: library,
          maximumBytes: MAX_WORKSHOP_STATE_BYTES,
          beforeOpen: beforeWorkshopManifestOpen,
        },
      );
      installed = parseInstalledWorkshopItems(source.toString("utf8"));
    } catch (error) {
      if (error?.code === "ENOENT") continue;
      recordWarning({
        code: "MANIFEST_REJECTED",
        message: "A Steam Workshop state file could not be parsed.",
      });
      continue;
    }

    for (const workshopItem of installed) {
      const root = path.join(
        library,
        "steamapps",
        "workshop",
        "content",
        WALLPAPER_ENGINE_APP_ID,
        workshopItem.id,
      );
      try {
        const files = await enumerateRegularFiles(root, {
          digestCache,
          trustedRoot: library,
        });
        const metadata = await readProjectMetadata(root, files, {
          trustedRoot: library,
          beforeProjectMetadataOpen,
        });
        const item = {
          id: workshopItem.id,
          ...metadata,
          manifestId: workshopItem.manifestId,
          timeUpdated: workshopItem.timeUpdated,
          fileCount: files.length,
          sizeBytes: files.reduce((total, file) => total + file.sizeBytes, 0),
          files,
          root,
          trustedRoot: library,
        };

        const previous = byId.get(item.id);
        if (!previous || BigInt(item.timeUpdated || 0) >= BigInt(previous.timeUpdated || 0)) {
          byId.set(item.id, item);
        }
      } catch (error) {
        recordWarning(safeWarning(error, workshopItem.id));
      }
    }
  }

  const items = [...byId.values()].sort((left, right) =>
    compareNumericStrings(left.id, right.id));
  if (omittedWarningCount > 0) warnings.push(SCAN_WARNINGS_OMITTED_WARNING);
  return { items, warnings };
}

function compareNumericStrings(left, right) {
  const normalizedLeft = left.replace(/^0+/u, "") || "0";
  const normalizedRight = right.replace(/^0+/u, "") || "0";
  if (normalizedLeft.length !== normalizedRight.length) {
    return normalizedLeft.length - normalizedRight.length;
  }
  return normalizedLeft < normalizedRight ? -1 : normalizedLeft > normalizedRight ? 1 : 0;
}

export function defaultPairingTokenPath(environment = process.env) {
  const stateRoot = environment.LOCALAPPDATA || path.join(os.homedir(), ".keira-companion");
  return path.join(stateRoot, "KEIRA Companion", "pairing-token");
}
