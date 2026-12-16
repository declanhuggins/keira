import { createHash, randomBytes } from "node:crypto";
import { constants } from "node:fs";
import { chmod, lstat, mkdir, open, rename, rm } from "node:fs/promises";
import os from "node:os";
import path from "node:path";

export const MAX_QUEUED_REQUESTS = 256;
export const MAX_REQUEST_FILE_BYTES = 64 * 1024;
export const MAX_REQUEST_FILE_PATH_BYTES = 4096;

const REQUEST_FILE_VERSION = 1;
const MAX_WORKSHOP_ITEM_ID = 18_446_744_073_709_551_615n;
const REQUEST_LOCK_WAIT_MS = 2_000;
const REQUEST_LOCK_RETRY_MS = 10;

export class RequestStoreError extends Error {
  constructor(message, code) {
    super(message);
    this.name = "RequestStoreError";
    this.code = code;
  }
}

export function validateWorkshopItemId(itemId) {
  if (
    typeof itemId !== "string" ||
    !/^[1-9]\d{0,19}$/u.test(itemId) ||
    BigInt(itemId) > MAX_WORKSHOP_ITEM_ID
  ) {
    throw new RequestStoreError(
      "itemId must be a non-zero unsigned 64-bit integer encoded as a decimal string",
      "INVALID_ITEM_ID",
    );
  }
  return itemId;
}

export function canonicalWorkshopURL(itemId) {
  return `https://steamcommunity.com/sharedfiles/filedetails/?id=${validateWorkshopItemId(itemId)}`;
}

export function defaultRequestFilePath(
  environment = process.env,
  homeDirectory = os.homedir(),
) {
  const stateRoot = environment.LOCALAPPDATA || path.join(homeDirectory, ".keira-companion");
  return path.join(stateRoot, "KEIRA Companion", "requests.json");
}

function resolveRequestFilePath(requestFile) {
  if (
    typeof requestFile !== "string" ||
    requestFile.length === 0 ||
    requestFile.includes("\0") ||
    Buffer.byteLength(requestFile, "utf8") > MAX_REQUEST_FILE_PATH_BYTES
  ) {
    throw new RequestStoreError("The request-file path is invalid or too long", "UNSAFE_PATH");
  }
  const resolved = path.resolve(requestFile);
  if (Buffer.byteLength(resolved, "utf8") > MAX_REQUEST_FILE_PATH_BYTES) {
    throw new RequestStoreError("The resolved request-file path is too long", "UNSAFE_PATH");
  }
  return resolved;
}

async function inspectExistingRequestFile(requestFile) {
  try {
    const info = await lstat(requestFile);
    if (info.isSymbolicLink() || !info.isFile()) {
      throw new RequestStoreError(
        "The request-file path must name a regular file, not a link",
        "UNSAFE_PATH",
      );
    }
    if (info.size > MAX_REQUEST_FILE_BYTES) {
      throw new RequestStoreError("The request file exceeds its size limit", "STATE_TOO_LARGE");
    }
    return info;
  } catch (error) {
    if (error?.code === "ENOENT") return undefined;
    throw error;
  }
}

function parseRequestFile(source) {
  let document;
  try {
    document = JSON.parse(source);
  } catch {
    throw new RequestStoreError("The request file is not valid JSON", "INVALID_STATE");
  }
  if (
    !document ||
    typeof document !== "object" ||
    Array.isArray(document) ||
    Object.keys(document).length !== 2 ||
    !Object.hasOwn(document, "version") ||
    !Object.hasOwn(document, "itemIds") ||
    document.version !== REQUEST_FILE_VERSION ||
    !Array.isArray(document.itemIds) ||
    document.itemIds.length > MAX_QUEUED_REQUESTS
  ) {
    throw new RequestStoreError("The request file has an unsupported format", "INVALID_STATE");
  }

  const itemIds = document.itemIds.map(validateWorkshopItemId);
  if (new Set(itemIds).size !== itemIds.length) {
    throw new RequestStoreError("The request file contains duplicate item IDs", "INVALID_STATE");
  }
  return itemIds;
}

async function loadRequestFile(requestFile) {
  const existing = await inspectExistingRequestFile(requestFile);
  if (!existing) return [];

  const noFollow = constants.O_NOFOLLOW ?? 0;
  const handle = await open(requestFile, constants.O_RDONLY | noFollow);
  try {
    const info = await handle.stat();
    if (!info.isFile()) {
      throw new RequestStoreError("The request-file path is not a regular file", "UNSAFE_PATH");
    }
    if (info.size > MAX_REQUEST_FILE_BYTES) {
      throw new RequestStoreError("The request file exceeds its size limit", "STATE_TOO_LARGE");
    }
    const source = await handle.readFile("utf8");
    await handle.chmod(0o600);
    return parseRequestFile(source);
  } finally {
    await handle.close();
  }
}

async function persistRequestFile(requestFile, itemIds) {
  await inspectExistingRequestFile(requestFile);
  const serialized = `${JSON.stringify({ version: REQUEST_FILE_VERSION, itemIds })}\n`;
  if (Buffer.byteLength(serialized, "utf8") > MAX_REQUEST_FILE_BYTES) {
    throw new RequestStoreError("The request file exceeds its size limit", "STATE_TOO_LARGE");
  }

  const temporaryFile = path.join(
    path.dirname(requestFile),
    `.${path.basename(requestFile)}.${process.pid}.${randomBytes(8).toString("hex")}.tmp`,
  );
  let temporaryCreated = false;
  try {
    const handle = await open(temporaryFile, "wx", 0o600);
    temporaryCreated = true;
    try {
      await handle.writeFile(serialized, "utf8");
      await handle.sync();
    } finally {
      await handle.close();
    }
    await rename(temporaryFile, requestFile);
    temporaryCreated = false;
    await chmod(requestFile, 0o600);
  } finally {
    if (temporaryCreated) await rm(temporaryFile, { force: true });
  }
}

function requestLockPath(requestFile) {
  const basename = path.basename(requestFile);
  const identifier = createHash("sha256")
    .update(process.platform === "win32" ? basename.toLowerCase() : basename)
    .digest("hex")
    .slice(0, 24);
  return path.join(path.dirname(requestFile), `.keira-requests-${identifier}.lock`);
}

function wait(milliseconds) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}

async function inspectExistingLock(lockFile) {
  try {
    const info = await lstat(lockFile);
    if (info.isSymbolicLink() || !info.isFile()) {
      throw new RequestStoreError("The request lock path is unsafe", "UNSAFE_PATH");
    }
  } catch (error) {
    if (error?.code !== "ENOENT") throw error;
  }
}

async function withRequestFileLock(requestFile, operation) {
  const lockFile = requestLockPath(requestFile);
  const deadline = Date.now() + REQUEST_LOCK_WAIT_MS;
  let handle;
  while (!handle) {
    try {
      handle = await open(lockFile, "wx", 0o600);
      await handle.writeFile(`${JSON.stringify({ pid: process.pid })}\n`, "utf8");
    } catch (error) {
      if (handle) {
        await handle.close();
        handle = undefined;
        await rm(lockFile, { force: true });
      }
      if (error?.code !== "EEXIST") throw error;
      await inspectExistingLock(lockFile);
      if (Date.now() >= deadline) {
        throw new RequestStoreError(
          "Another companion process is updating the request queue",
          "STATE_LOCKED",
        );
      }
      await wait(REQUEST_LOCK_RETRY_MS);
    }
  }

  try {
    return await operation();
  } finally {
    await handle.close();
    await rm(lockFile, { force: true });
  }
}

export class WorkshopRequestStore {
  #operation = Promise.resolve();
  #requestFile;
  #maxRequests;

  constructor({
    requestFile = defaultRequestFilePath(),
    maxRequests = MAX_QUEUED_REQUESTS,
  } = {}) {
    if (!Number.isInteger(maxRequests) || maxRequests < 1 || maxRequests > MAX_QUEUED_REQUESTS) {
      throw new Error(`maxRequests must be between 1 and ${MAX_QUEUED_REQUESTS}`);
    }
    this.#requestFile = resolveRequestFilePath(requestFile);
    this.#maxRequests = maxRequests;
  }

  #run(operation) {
    const result = this.#operation.then(operation, operation);
    this.#operation = result.then(() => undefined, () => undefined);
    return result;
  }

  async #load() {
    await mkdir(path.dirname(this.#requestFile), { recursive: true, mode: 0o700 });
    const itemIds = await loadRequestFile(this.#requestFile);
    if (itemIds.length > this.#maxRequests) {
      throw new RequestStoreError(
        "The request file contains more entries than this server permits",
        "QUEUE_FULL",
      );
    }
    return itemIds;
  }

  list() {
    return this.#run(async () => {
      await mkdir(path.dirname(this.#requestFile), { recursive: true, mode: 0o700 });
      return withRequestFileLock(this.#requestFile, async () => {
        const itemIds = await this.#load();
        return [...itemIds];
      });
    });
  }

  add(itemId, { prunableItemIds = new Set() } = {}) {
    const validatedItemId = validateWorkshopItemId(itemId);
    return this.#run(async () => {
      await mkdir(path.dirname(this.#requestFile), { recursive: true, mode: 0o700 });
      return withRequestFileLock(this.#requestFile, async () => {
        const itemIds = await this.#load();
        if (itemIds.includes(validatedItemId)) {
          return { created: false, itemIds: [...itemIds] };
        }

        let retainedItemIds = itemIds;
        if (retainedItemIds.length >= this.#maxRequests) {
          retainedItemIds = retainedItemIds.filter((queuedItemId) =>
            !prunableItemIds.has(queuedItemId));
        }
        if (retainedItemIds.length >= this.#maxRequests) {
          throw new RequestStoreError("The Workshop request queue is full", "QUEUE_FULL");
        }

        const nextItemIds = [...retainedItemIds, validatedItemId];
        await persistRequestFile(this.#requestFile, nextItemIds);
        return { created: true, itemIds: [...nextItemIds] };
      });
    });
  }
}
