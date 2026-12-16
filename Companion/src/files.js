import { createHash } from "node:crypto";
import { constants } from "node:fs";
import { lstat, open, opendir, realpath } from "node:fs/promises";
import path from "node:path";

export const MAX_PORTABLE_PATH_BYTES = 16 * 1024;
export const MAX_PORTABLE_DOWNLOAD_PATH_BYTES = 32 * 1024;
export const MAX_PORTABLE_SEGMENT_BYTES = 255;
export const MAX_PORTABLE_FILE_COUNT = 100_000;
export const MAX_PORTABLE_ENTRY_COUNT = 200_000;
export const MAX_PORTABLE_DIRECTORY_DEPTH = 64;
export const MAX_PORTABLE_FILE_BYTES = 8 * 1024 * 1024 * 1024;
export const MAX_PORTABLE_ITEM_BYTES = 12 * 1024 * 1024 * 1024;
export const MAX_DIGEST_CACHE_ENTRIES = 100_000;
export const MAX_BOUNDED_READ_BYTES = 64 * 1024 * 1024;
export const IOS_SYNC_MARKER_PATH = ".keira-ios-sync.json";

const HASH_BUFFER_BYTES = 1024 * 1024;
const READ_BUFFER_BYTES = 64 * 1024;
const enumeratedFileSnapshots = new WeakMap();

export class UnsafeFilesystemEntryError extends Error {
  constructor(message, code = "UNSAFE_ENTRY") {
    super(message);
    this.name = "UnsafeFilesystemEntryError";
    this.code = code;
  }
}

function fileIdentityKey(info) {
  return [info.dev, info.ino, info.size, info.mtimeNs, info.ctimeNs].join(":");
}

/** A bounded LRU of digests for unchanged regular-file identities. */
export class FileDigestCache {
  #entries = new Map();
  #hitCount = 0;
  #missCount = 0;

  constructor(maxEntries = MAX_DIGEST_CACHE_ENTRIES) {
    if (
      !Number.isSafeInteger(maxEntries) ||
      maxEntries < 1 ||
      maxEntries > MAX_DIGEST_CACHE_ENTRIES
    ) {
      throw new Error(
        `maxEntries must be a positive integer no greater than ${MAX_DIGEST_CACHE_ENTRIES}`,
      );
    }
    this.maxEntries = maxEntries;
  }

  get size() {
    return this.#entries.size;
  }

  get hitCount() {
    return this.#hitCount;
  }

  get missCount() {
    return this.#missCount;
  }

  get(info) {
    const key = fileIdentityKey(info);
    const digest = this.#entries.get(key);
    if (digest === undefined) {
      this.#missCount += 1;
      return undefined;
    }
    this.#entries.delete(key);
    this.#entries.set(key, digest);
    this.#hitCount += 1;
    return digest;
  }

  set(info, digest) {
    const key = fileIdentityKey(info);
    this.#entries.delete(key);
    this.#entries.set(key, digest);
    while (this.#entries.size > this.maxEntries) {
      this.#entries.delete(this.#entries.keys().next().value);
    }
  }
}

function comparePaths(left, right) {
  return left < right ? -1 : left > right ? 1 : 0;
}

function assertSafeSegment(segment) {
  if (
    !segment ||
    segment === "." ||
    segment === ".." ||
    segment.includes("/") ||
    segment.includes("\\") ||
    segment.includes("\0")
  ) {
    throw new UnsafeFilesystemEntryError("Unsafe path segment", "UNSAFE_PATH");
  }
}

function portableLimits(options) {
  const limits = {
    maximumFileCount: options.maximumFileCount ?? MAX_PORTABLE_FILE_COUNT,
    maximumEntryCount: options.maximumEntryCount ?? MAX_PORTABLE_ENTRY_COUNT,
    maximumDirectoryDepth:
      options.maximumDirectoryDepth ?? MAX_PORTABLE_DIRECTORY_DEPTH,
    maximumFileBytes: options.maximumFileBytes ?? MAX_PORTABLE_FILE_BYTES,
    maximumItemBytes: options.maximumItemBytes ?? MAX_PORTABLE_ITEM_BYTES,
  };
  for (const [key, hardMaximum] of [
    ["maximumFileCount", MAX_PORTABLE_FILE_COUNT],
    ["maximumEntryCount", MAX_PORTABLE_ENTRY_COUNT],
    ["maximumDirectoryDepth", MAX_PORTABLE_DIRECTORY_DEPTH],
    ["maximumFileBytes", MAX_PORTABLE_FILE_BYTES],
    ["maximumItemBytes", MAX_PORTABLE_ITEM_BYTES],
  ]) {
    if (!Number.isSafeInteger(limits[key]) || limits[key] < 1 || limits[key] > hardMaximum) {
      throw new Error(`${key} must be a positive integer no greater than ${hardMaximum}`);
    }
  }
  return limits;
}

export function validatePortableRelativePath(segments) {
  if (!Array.isArray(segments) || segments.length === 0) {
    throw new UnsafeFilesystemEntryError("A portable file path is required", "UNSAFE_PATH");
  }
  for (const segment of segments) {
    assertSafeSegment(segment);
    if (
      segment.includes(":") ||
      Buffer.byteLength(segment, "utf8") > MAX_PORTABLE_SEGMENT_BYTES
    ) {
      throw new UnsafeFilesystemEntryError("Wallpaper path is not portable", "UNSAFE_PATH");
    }
  }
  const portablePath = segments.join("/");
  let encodedPath;
  try {
    encodedPath = segments.map(encodeURIComponent).join("/");
  } catch {
    throw new UnsafeFilesystemEntryError("Wallpaper path is not portable", "UNSAFE_PATH");
  }
  const longestDownloadPath =
    `/v1/items/${"9".repeat(20)}/files/${encodedPath}`;
  if (
    portablePath === IOS_SYNC_MARKER_PATH ||
    Buffer.byteLength(portablePath, "utf8") > MAX_PORTABLE_PATH_BYTES ||
    Buffer.byteLength(longestDownloadPath, "utf8") > MAX_PORTABLE_DOWNLOAD_PATH_BYTES
  ) {
    throw new UnsafeFilesystemEntryError("Wallpaper path is reserved or too long", "UNSAFE_PATH");
  }
  return {
    path: portablePath,
    collisionKey: portablePath.normalize("NFC").toLocaleLowerCase("en-US"),
  };
}

function sameFileSnapshot(left, right) {
  return left.dev === right.dev &&
    left.ino === right.ino &&
    left.size === right.size &&
    left.mtimeNs === right.mtimeNs &&
    left.ctimeNs === right.ctimeNs;
}

async function openReadOnlyNoFollow(candidate) {
  if (constants.O_NOFOLLOW === undefined) {
    return open(candidate, constants.O_RDONLY);
  }
  try {
    return await open(candidate, constants.O_RDONLY | constants.O_NOFOLLOW);
  } catch (error) {
    // Some Windows filesystems expose the constant but reject the flag. The
    // surrounding lstat/fstat identity checks remain the no-follow fallback.
    if (error?.code !== "EINVAL") throw error;
    return open(candidate, constants.O_RDONLY);
  }
}

async function hashRegularFileSnapshot(
  candidate,
  canonicalRoot,
  buffer,
  limits,
  digestCache,
) {
  const handle = await openReadOnlyNoFollow(candidate.absolutePath);
  try {
    const before = await handle.stat({ bigint: true });
    if (!before.isFile() || !sameFileSnapshot(candidate.info, before)) {
      throw new UnsafeFilesystemEntryError("Wallpaper file changed while it was scanned");
    }
    if (before.size < 0n || before.size > BigInt(limits.maximumFileBytes)) {
      throw new UnsafeFilesystemEntryError("Wallpaper file exceeds the transfer limit");
    }
    const sizeBytes = Number(before.size);
    const modifiedAtMsValue = before.mtimeNs / 1_000_000n;
    if (
      modifiedAtMsValue < 0n ||
      modifiedAtMsValue > BigInt(Number.MAX_SAFE_INTEGER)
    ) {
      throw new UnsafeFilesystemEntryError("Wallpaper file timestamp is not portable");
    }

    let sha256 = digestCache?.get(before);
    let hash;
    if (sha256 === undefined) {
      hash = createHash("sha256");
      let position = 0;
      while (position < sizeBytes) {
        const length = Math.min(buffer.length, sizeBytes - position);
        const { bytesRead } = await handle.read(buffer, 0, length, position);
        if (bytesRead === 0) {
          throw new UnsafeFilesystemEntryError("Wallpaper file changed while it was hashed");
        }
        hash.update(buffer.subarray(0, bytesRead));
        position += bytesRead;
      }
    }

    const [after, pathInfo, canonicalFile] = await Promise.all([
      handle.stat({ bigint: true }),
      lstat(candidate.absolutePath, { bigint: true }),
      realpath(candidate.absolutePath),
    ]);
    if (
      !sameFileSnapshot(before, after) ||
      !sameFileSnapshot(before, pathInfo) ||
      pathInfo.isSymbolicLink() ||
      !pathInfo.isFile() ||
      !isPathInside(canonicalRoot, canonicalFile)
    ) {
      throw new UnsafeFilesystemEntryError("Wallpaper file changed while it was hashed");
    }
    if (sha256 === undefined) {
      sha256 = hash.digest("hex");
      digestCache?.set(before, sha256);
    }
    return {
      sizeBytes,
      modifiedAtMs: Number(modifiedAtMsValue),
      sha256,
    };
  } finally {
    await handle.close();
  }
}

function isPathInsideOrEqual(root, candidate) {
  return path.resolve(root) === path.resolve(candidate) || isPathInside(root, candidate);
}

async function assertNoSymbolicLinkComponents(candidate, trustedRoot = candidate) {
  const absolutePath = path.resolve(candidate);
  const absoluteTrustedRoot = path.resolve(trustedRoot);
  if (!isPathInsideOrEqual(absoluteTrustedRoot, absolutePath)) {
    throw new UnsafeFilesystemEntryError("Wallpaper root escapes its trusted library");
  }
  const relativeSegments = path.relative(absoluteTrustedRoot, absolutePath)
    .split(path.sep)
    .filter(Boolean);
  let current = absoluteTrustedRoot;
  if ((await lstat(current)).isSymbolicLink()) {
    throw new UnsafeFilesystemEntryError("Wallpaper path contains a symbolic link");
  }
  for (const segment of relativeSegments) {
    current = path.join(current, segment);
    if ((await lstat(current)).isSymbolicLink()) {
      throw new UnsafeFilesystemEntryError("Wallpaper path contains a symbolic link");
    }
  }
}

export function isPathInside(root, candidate) {
  const relative = path.relative(root, candidate);
  return (
    relative !== "" &&
    relative !== ".." &&
    !relative.startsWith(`..${path.sep}`) &&
    !path.isAbsolute(relative)
  );
}

/** Enumerate regular files without ever following symbolic links or junctions. */
export async function enumerateRegularFiles(root, options = {}) {
  const limits = portableLimits(options);
  await assertNoSymbolicLinkComponents(root, options.trustedRoot ?? root);
  const rootInfo = await lstat(root);
  if (rootInfo.isSymbolicLink() || !rootInfo.isDirectory()) {
    throw new UnsafeFilesystemEntryError("Wallpaper root must be a real directory");
  }

  const canonicalRoot = await realpath(root);
  const candidates = [];
  const collisionKeys = new Set();
  let totalEntryCount = 0;
  let totalSizeBytes = 0;

  async function visit(directory, segments) {
    const entries = [];
    const directoryHandle = await opendir(directory);
    try {
      while (true) {
        const entry = await directoryHandle.read();
        if (entry === null) break;
        totalEntryCount += 1;
        if (totalEntryCount > limits.maximumEntryCount) {
          throw new UnsafeFilesystemEntryError("Wallpaper contains too many entries");
        }
        entries.push(entry);
      }
    } finally {
      await directoryHandle.close();
    }
    entries.sort((left, right) => comparePaths(left.name, right.name));

    for (const entry of entries) {
      assertSafeSegment(entry.name);
      if (
        entry.name.includes(":") ||
        Buffer.byteLength(entry.name, "utf8") > MAX_PORTABLE_SEGMENT_BYTES
      ) {
        throw new UnsafeFilesystemEntryError("Wallpaper path is not portable", "UNSAFE_PATH");
      }
      const nextSegments = [...segments, entry.name];
      const portable = validatePortableRelativePath(nextSegments);
      const absolutePath = path.join(directory, entry.name);
      const info = await lstat(absolutePath, { bigint: true });
      if (info.isSymbolicLink()) {
        throw new UnsafeFilesystemEntryError("Wallpaper contains a symbolic link");
      }
      if (info.isDirectory()) {
        if (nextSegments.length > limits.maximumDirectoryDepth) {
          throw new UnsafeFilesystemEntryError("Wallpaper directory nesting is too deep");
        }
        await visit(absolutePath, nextSegments);
        continue;
      }
      if (!info.isFile()) {
        throw new UnsafeFilesystemEntryError("Wallpaper contains a non-regular file");
      }

      const canonicalFile = await realpath(absolutePath);
      if (!isPathInside(canonicalRoot, canonicalFile)) {
        throw new UnsafeFilesystemEntryError("Wallpaper file resolves outside its root");
      }
      if (collisionKeys.has(portable.collisionKey)) {
        throw new UnsafeFilesystemEntryError("Wallpaper contains colliding portable paths");
      }
      collisionKeys.add(portable.collisionKey);
      candidates.push({
        absolutePath,
        info,
        path: portable.path,
      });
      if (candidates.length > limits.maximumFileCount) {
        throw new UnsafeFilesystemEntryError("Wallpaper contains too many files");
      }
      if (info.size < 0n || info.size > BigInt(limits.maximumFileBytes)) {
        throw new UnsafeFilesystemEntryError("Wallpaper file exceeds the transfer limit");
      }
      totalSizeBytes += Number(info.size);
      if (!Number.isSafeInteger(totalSizeBytes) || totalSizeBytes > limits.maximumItemBytes) {
        throw new UnsafeFilesystemEntryError("Wallpaper exceeds the transfer limit");
      }
    }
  }

  await visit(root, []);
  const buffer = Buffer.allocUnsafe(HASH_BUFFER_BYTES);
  const files = [];
  for (const candidate of candidates) {
    const snapshot = await hashRegularFileSnapshot(
      candidate,
      canonicalRoot,
      buffer,
      limits,
      options.digestCache,
    );
    const file = { path: candidate.path, ...snapshot };
    enumeratedFileSnapshots.set(file, candidate.info);
    files.push(file);
  }
  return files;
}

async function inspectRegularFilePath(root, segments) {
  let candidate = root;
  let finalInfo;
  for (let index = 0; index < segments.length; index += 1) {
    const segment = segments[index];
    assertSafeSegment(segment);
    candidate = path.join(candidate, segment);
    const info = await lstat(candidate, { bigint: true });
    if (info.isSymbolicLink()) {
      throw new UnsafeFilesystemEntryError("Symbolic links are not downloadable");
    }
    const isFinal = index === segments.length - 1;
    if (!isFinal && !info.isDirectory()) {
      throw new UnsafeFilesystemEntryError("Invalid file path", "NOT_FOUND");
    }
    if (isFinal && !info.isFile()) {
      throw new UnsafeFilesystemEntryError("Not a regular file", "NOT_FOUND");
    }
    if (isFinal) finalInfo = info;
  }
  return { absolutePath: candidate, info: finalInfo };
}

/**
 * Resolve and open a decoded protocol path without handing the caller a second
 * pathname race. The caller owns the returned handle and must close it or give
 * it to a handle-backed stream with autoClose enabled.
 */
export async function resolveRegularFile(root, segments, options = {}) {
  if (!Array.isArray(segments) || segments.length === 0) {
    throw new UnsafeFilesystemEntryError("A file path is required", "UNSAFE_PATH");
  }

  await assertNoSymbolicLinkComponents(root, options.trustedRoot ?? root);
  const rootInfo = await lstat(root);
  if (rootInfo.isSymbolicLink() || !rootInfo.isDirectory()) {
    throw new UnsafeFilesystemEntryError("Wallpaper root is unsafe");
  }
  const canonicalRoot = await realpath(root);
  const validated = await inspectRegularFilePath(root, segments);
  if (
    options.expectedInfo !== undefined &&
    !sameFileSnapshot(options.expectedInfo, validated.info)
  ) {
    throw new UnsafeFilesystemEntryError("Wallpaper file changed after enumeration");
  }
  const canonicalFile = await realpath(validated.absolutePath);
  if (!isPathInside(canonicalRoot, canonicalFile)) {
    throw new UnsafeFilesystemEntryError("File resolves outside its wallpaper");
  }

  await options.beforeOpen?.({ absolutePath: validated.absolutePath });
  let handle;
  try {
    handle = await openReadOnlyNoFollow(validated.absolutePath);
  } catch (error) {
    if (error?.code === "ELOOP" || error?.code === "EMLINK") {
      throw new UnsafeFilesystemEntryError("Symbolic links are not downloadable");
    }
    throw error;
  }

  try {
    const openedInfo = await handle.stat({ bigint: true });
    await assertNoSymbolicLinkComponents(root, options.trustedRoot ?? root);
    const rechecked = await inspectRegularFilePath(root, segments);
    const recheckedCanonicalFile = await realpath(rechecked.absolutePath);
    if (
      !openedInfo.isFile() ||
      !sameFileSnapshot(validated.info, openedInfo) ||
      (options.expectedInfo !== undefined &&
        !sameFileSnapshot(options.expectedInfo, openedInfo)) ||
      !sameFileSnapshot(openedInfo, rechecked.info) ||
      !isPathInside(canonicalRoot, recheckedCanonicalFile)
    ) {
      throw new UnsafeFilesystemEntryError("Wallpaper file changed while it was opened");
    }
    const maximumBytes = options.maximumBytes ?? MAX_PORTABLE_FILE_BYTES;
    if (
      !Number.isSafeInteger(maximumBytes) ||
      maximumBytes < 1 ||
      maximumBytes > MAX_PORTABLE_FILE_BYTES
    ) {
      throw new Error(
        `maximumBytes must be a positive integer no greater than ${MAX_PORTABLE_FILE_BYTES}`,
      );
    }
    if (openedInfo.size < 0n || openedInfo.size > BigInt(maximumBytes)) {
      throw new UnsafeFilesystemEntryError("Wallpaper file exceeds the transfer limit");
    }
    if (
      options.requirePrivateFile === true &&
      process.platform !== "win32" &&
      (openedInfo.mode & 0o077n) !== 0n
    ) {
      throw new UnsafeFilesystemEntryError("Private state file has unsafe permissions");
    }
    const modifiedAtMs = openedInfo.mtimeNs / 1_000_000n;
    if (modifiedAtMs < 0n || modifiedAtMs > BigInt(Number.MAX_SAFE_INTEGER)) {
      throw new UnsafeFilesystemEntryError("Wallpaper file timestamp is not portable");
    }
    return {
      absolutePath: validated.absolutePath,
      handle,
      snapshot: openedInfo,
      info: {
        size: Number(openedInfo.size),
        mtimeMs: Number(modifiedAtMs),
      },
    };
  } catch (error) {
    await handle.close();
    throw error;
  }
}

/** Read a stable regular-file handle without allocating beyond maximumBytes. */
export async function readBoundedRegularFile(root, segments, options = {}) {
  const maximumBytes = options.maximumBytes;
  if (
    !Number.isSafeInteger(maximumBytes) ||
    maximumBytes < 1 ||
    maximumBytes > MAX_BOUNDED_READ_BYTES
  ) {
    throw new Error(
      `maximumBytes must be a positive integer no greater than ${MAX_BOUNDED_READ_BYTES}`,
    );
  }
  const opened = await resolveRegularFile(root, segments, options);
  try {
    const chunks = [];
    const buffer = Buffer.allocUnsafe(Math.min(READ_BUFFER_BYTES, maximumBytes + 1));
    let position = 0;
    while (true) {
      const remainingWithSentinel = maximumBytes - position + 1;
      const length = Math.min(buffer.length, remainingWithSentinel);
      const { bytesRead } = await opened.handle.read(buffer, 0, length, position);
      if (bytesRead === 0) break;
      position += bytesRead;
      if (position > maximumBytes) {
        throw new UnsafeFilesystemEntryError("Regular file exceeds its bounded read limit");
      }
      chunks.push(Buffer.from(buffer.subarray(0, bytesRead)));
    }
    const after = await opened.handle.stat({ bigint: true });
    if (
      position !== Number(opened.snapshot.size) ||
      !sameFileSnapshot(opened.snapshot, after)
    ) {
      throw new UnsafeFilesystemEntryError("Regular file changed while it was read");
    }
    return Buffer.concat(chunks, position);
  } finally {
    await opened.handle.close();
  }
}

/** Read bytes only if this exact file record came from the current enumeration snapshot. */
export async function readEnumeratedRegularFile(root, file, options = {}) {
  const expectedInfo = enumeratedFileSnapshots.get(file);
  if (expectedInfo === undefined || typeof file?.path !== "string") {
    throw new UnsafeFilesystemEntryError("Unknown enumerated file snapshot");
  }
  return readBoundedRegularFile(root, file.path.split("/"), {
    ...options,
    expectedInfo,
  });
}

export function decodeProtocolPath(rawPath) {
  if (typeof rawPath !== "string" || rawPath.length === 0) {
    throw new UnsafeFilesystemEntryError("A file path is required", "UNSAFE_PATH");
  }
  return rawPath.split("/").map((rawSegment) => {
    if (!rawSegment) {
      throw new UnsafeFilesystemEntryError("Empty path segment", "UNSAFE_PATH");
    }
    let segment;
    try {
      segment = decodeURIComponent(rawSegment);
    } catch {
      throw new UnsafeFilesystemEntryError("Invalid path encoding", "UNSAFE_PATH");
    }
    assertSafeSegment(segment);
    return segment;
  });
}
