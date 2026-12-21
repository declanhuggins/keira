import { lstatSync } from "node:fs";
import os from "node:os";
import path from "node:path";

// Keep both files in the same directory, including on case-sensitive hosts
// where an earlier installation used the uppercase product name.
export function companionStateDirectory(environment = process.env, homeDirectory = os.homedir()) {
  const root = environment.LOCALAPPDATA || path.join(homeDirectory, ".keira-companion");
  const current = path.join(root, "Keira Companion");
  const legacy = path.join(root, "KEIRA Companion");
  for (const directory of [current, legacy]) {
    const entry = lstatSync(directory, { throwIfNoEntry: false });
    if (!entry) continue;
    if (!entry.isDirectory() || entry.isSymbolicLink()) {
      throw new Error("Expected a regular Keira Companion state directory");
    }
    return directory;
  }
  return current;
}
