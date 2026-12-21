import fs from "node:fs";
import os from "node:os";
import path from "node:path";

function stateDirectoryExists(directory) {
  const entry = fs.lstatSync(directory, { throwIfNoEntry: false });
  if (!entry) return false;
  if (!entry.isDirectory() || entry.isSymbolicLink()) {
    throw new Error("Expected a regular Keira Companion state directory");
  }
  return true;
}

export function companionStateDirectory(environment = process.env, homeDirectory = os.homedir()) {
  const root = environment.LOCALAPPDATA || path.join(homeDirectory, ".keira-companion");
  return migrateStateDirectory(path.join(root, "Keira Companion"), path.join(root, "KEIRA Companion"));
}

export function migrateStateDirectory(current, legacy) {
  // On Windows both paths can point to one directory. Check the actual
  // spelling before renaming and leave two distinct stores untouched.
  if (stateDirectoryExists(current)) {
    const actual = path.basename(fs.realpathSync.native(current));
    if (actual !== path.basename(legacy)) return current;
  }
  if (!stateDirectoryExists(legacy)) return current;

  try {
    // Move the token, queue and any locks together, without a temporary path.
    fs.renameSync(legacy, current);
  } catch (error) {
    // Another process may have completed the move, or Windows may have
    // locked the directory. In either case, reuse the existing state.
    if (stateDirectoryExists(current)) return current;
    if (stateDirectoryExists(legacy)) return legacy;
    throw error;
  }
  return current;
}
