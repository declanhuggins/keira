import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { mkdir, open } from "node:fs/promises";
import http from "node:http";
import path from "node:path";
import { pipeline } from "node:stream/promises";

import {
  decodeProtocolPath,
  FileDigestCache,
  readBoundedRegularFile,
  resolveRegularFile,
  UnsafeFilesystemEntryError,
} from "./files.js";
import {
  canonicalWorkshopURL,
  defaultRequestFilePath,
  RequestStoreError,
  validateWorkshopItemId,
  WorkshopRequestStore,
} from "./requests.js";
import { scanWorkshopLibrary, WALLPAPER_ENGINE_APP_ID } from "./steam.js";

export const PROTOCOL_VERSION = 1;
export const MAX_REQUEST_BODY_BYTES = 1024;
export const MAX_ENCODED_MANIFEST_BYTES = 15 * 1024 * 1024;
export const MAX_PAIRING_TOKEN_BYTES = 256;

const DEFAULT_REQUEST_RATE_LIMIT = 30;
const DEFAULT_REQUEST_RATE_WINDOW_MS = 60 * 1000;
const MIN_ENCODED_MANIFEST_BYTES = 512;

const MANIFEST_ITEMS_OMITTED_WARNING = Object.freeze({
  code: "MANIFEST_ITEMS_OMITTED",
  message: "One or more installed items were omitted to keep the manifest within its size limit.",
});
const MANIFEST_WARNINGS_OMITTED_WARNING = Object.freeze({
  code: "MANIFEST_WARNINGS_OMITTED",
  message: "One or more catalog warnings were omitted to keep the manifest within its size limit.",
});

class HTTPError extends Error {
  constructor(statusCode, code, headers = {}) {
    super(code);
    this.name = "HTTPError";
    this.statusCode = statusCode;
    this.code = code;
    this.headers = headers;
  }
}

export function generatePairingToken() {
  return randomBytes(32).toString("base64url");
}

function validateToken(token) {
  const byteCount = typeof token === "string" ? Buffer.byteLength(token, "utf8") : 0;
  if (
    typeof token !== "string" ||
    byteCount < 20 ||
    byteCount > MAX_PAIRING_TOKEN_BYTES ||
    !/^[\x21-\x7e]+$/u.test(token)
  ) {
    throw new Error(
      `Pairing token must contain 20-${MAX_PAIRING_TOKEN_BYTES} visible ASCII characters`,
    );
  }
  return token;
}

async function loadPersistedPairingToken(resolved) {
  const directory = path.dirname(resolved);
  const data = await readBoundedRegularFile(directory, [path.basename(resolved)], {
    trustedRoot: directory,
    maximumBytes: MAX_PAIRING_TOKEN_BYTES + 2,
    requirePrivateFile: true,
  });
  const source = data.toString("utf8");
  if (!Buffer.from(source, "utf8").equals(data)) {
    throw new Error("Pairing token file is not valid UTF-8");
  }
  const token = source.endsWith("\r\n")
    ? source.slice(0, -2)
    : source.endsWith("\n")
      ? source.slice(0, -1)
      : source;
  return validateToken(token);
}

export async function loadOrCreatePairingToken(tokenFile) {
  if (!tokenFile) return generatePairingToken();
  const resolved = path.resolve(tokenFile);
  await mkdir(path.dirname(resolved), { recursive: true });

  try {
    return await loadPersistedPairingToken(resolved);
  } catch (error) {
    if (error?.code !== "ENOENT") throw error;
  }

  const generated = generatePairingToken();
  try {
    const handle = await open(resolved, "wx", 0o600);
    try {
      await handle.writeFile(`${generated}\n`, "utf8");
    } finally {
      await handle.close();
    }
    return generated;
  } catch (error) {
    if (error?.code !== "EEXIST") throw error;
    return loadPersistedPairingToken(resolved);
  }
}

function tokenMatches(header, token) {
  if (typeof header !== "string" || !header.startsWith("Bearer ")) return false;
  const supplied = Buffer.from(header.slice("Bearer ".length), "utf8");
  const expected = Buffer.from(token, "utf8");
  return supplied.length === expected.length && timingSafeEqual(supplied, expected);
}

function sendJSON(response, statusCode, body, extraHeaders = {}, omitBody = false) {
  const data = Buffer.from(`${JSON.stringify(body)}\n`, "utf8");
  response.writeHead(statusCode, {
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": data.length,
    "Cache-Control": "no-store",
    "X-Content-Type-Options": "nosniff",
    ...extraHeaders,
  });
  response.end(omitBody ? undefined : data);
}

function publicItem(item) {
  return {
    id: item.id,
    ...(item.title ? { title: item.title } : {}),
    ...(item.description ? { description: item.description } : {}),
    ...(item.type ? { type: item.type } : {}),
    contentRating: item.contentRating ?? "mature",
    ...(item.entrypoint ? { entrypoint: item.entrypoint } : {}),
    ...(item.preview ? { preview: item.preview } : {}),
    manifestId: item.manifestId,
    timeUpdated: item.timeUpdated,
    fileCount: item.fileCount,
    sizeBytes: item.sizeBytes,
    files: item.files.map((file) => ({
      ...file,
      downloadPath: `/v1/items/${item.id}/files/${file.path
        .split("/")
        .map(encodeURIComponent)
        .join("/")}`,
    })),
  };
}

function manifestBody(generatedAt, items, warnings) {
  return {
    protocolVersion: PROTOCOL_VERSION,
    appId: WALLPAPER_ENGINE_APP_ID,
    generatedAt,
    items,
    warnings,
  };
}

function encodedJSONBytes(value) {
  return Buffer.byteLength(JSON.stringify(value), "utf8");
}

function encodedListPayloadBytes(byteLengths) {
  if (byteLengths.length === 0) return 0;
  return byteLengths.reduce((total, byteLength) => total + byteLength, 0) +
    byteLengths.length - 1;
}

function appendedListPayloadBytes(payloadBytes, entryCount, entryBytes) {
  return payloadBytes + entryBytes + (entryCount > 0 ? 1 : 0);
}

export function buildBoundedManifest(scan, generatedAt, maximumBytes) {
  const emptyBytes = encodedJSONBytes(manifestBody(generatedAt, [], [])) + 1;
  const warningBytes = (warnings) =>
    encodedListPayloadBytes(warnings.map(encodedJSONBytes));
  const reserveWarnings = [
    MANIFEST_ITEMS_OMITTED_WARNING,
    ...(scan.warnings.length > 0 ? [MANIFEST_WARNINGS_OMITTED_WARNING] : []),
  ];
  const reserveBytes = warningBytes(reserveWarnings);
  if (emptyBytes + reserveBytes > maximumBytes) {
    throw new Error("maximumManifestBytes is too small for a bounded manifest response");
  }

  const acceptedItems = [];
  const publicItems = [];
  let itemPayloadBytes = 0;
  let omittedItemCount = 0;
  for (const item of scan.items) {
    const projected = publicItem(item);
    const projectedBytes = encodedJSONBytes(projected);
    const candidateItemPayloadBytes = itemPayloadBytes + projectedBytes +
      (publicItems.length > 0 ? 1 : 0);
    if (emptyBytes + candidateItemPayloadBytes + reserveBytes <= maximumBytes) {
      acceptedItems.push(item);
      publicItems.push(projected);
      itemPayloadBytes = candidateItemPayloadBytes;
    } else {
      omittedItemCount += 1;
    }
  }

  const warnings = [];
  let warningPayloadBytes = 0;
  if (omittedItemCount > 0) {
    const itemWarningBytes = encodedJSONBytes(MANIFEST_ITEMS_OMITTED_WARNING);
    warningPayloadBytes = appendedListPayloadBytes(
      warningPayloadBytes,
      warnings.length,
      itemWarningBytes,
    );
    warnings.push(MANIFEST_ITEMS_OMITTED_WARNING);
  }
  const omittedWarningsBytes = encodedJSONBytes(MANIFEST_WARNINGS_OMITTED_WARNING);
  let omittedWarningCount = 0;
  for (const warning of scan.warnings) {
    const encodedWarningBytes = encodedJSONBytes(warning);
    const candidatePayloadBytes = appendedListPayloadBytes(
      warningPayloadBytes,
      warnings.length,
      encodedWarningBytes,
    );
    const reservedPayloadBytes = appendedListPayloadBytes(
      candidatePayloadBytes,
      warnings.length + 1,
      omittedWarningsBytes,
    );
    if (
      emptyBytes + itemPayloadBytes + reservedPayloadBytes <= maximumBytes
    ) {
      warningPayloadBytes = candidatePayloadBytes;
      warnings.push(warning);
    } else {
      omittedWarningCount += 1;
    }
  }
  if (omittedWarningCount > 0) {
    warnings.push(MANIFEST_WARNINGS_OMITTED_WARNING);
  }

  const body = manifestBody(generatedAt, publicItems, warnings);
  if (encodedJSONBytes(body) + 1 > maximumBytes) {
    throw new Error("Internal error: bounded manifest exceeds its encoded limit");
  }
  return { body, items: acceptedItems };
}

function contentType(filePath) {
  const types = {
    ".json": "application/json",
    ".html": "text/html; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".png": "image/png",
    ".gif": "image/gif",
    ".webp": "image/webp",
    ".mp4": "video/mp4",
    ".webm": "video/webm",
    ".mp3": "audio/mpeg",
    ".ogg": "audio/ogg",
  };
  return types[path.extname(filePath).toLowerCase()] || "application/octet-stream";
}

function parseRange(value, size) {
  if (!value) return null;
  const match = /^bytes=(\d*)-(\d*)$/u.exec(value);
  if (!match || (!match[1] && !match[2]) || size === 0) return false;

  let start;
  let end;
  if (!match[1]) {
    const suffixLength = Number(match[2]);
    if (!Number.isSafeInteger(suffixLength) || suffixLength <= 0) return false;
    start = Math.max(0, size - suffixLength);
    end = size - 1;
  } else {
    start = Number(match[1]);
    end = match[2] ? Number(match[2]) : size - 1;
  }
  if (
    !Number.isSafeInteger(start) ||
    !Number.isSafeInteger(end) ||
    start < 0 ||
    end < start ||
    start >= size
  ) {
    return false;
  }
  return { start, end: Math.min(end, size - 1) };
}

function stripQuery(requestURL) {
  return (requestURL || "/").split("?", 1)[0];
}

function createRequestRateLimiter({
  max = DEFAULT_REQUEST_RATE_LIMIT,
  windowMs = DEFAULT_REQUEST_RATE_WINDOW_MS,
  now = () => Date.now(),
} = {}) {
  if (
    !Number.isInteger(max) ||
    max < 1 ||
    max > DEFAULT_REQUEST_RATE_LIMIT ||
    !Number.isInteger(windowMs) ||
    windowMs < DEFAULT_REQUEST_RATE_WINDOW_MS
  ) {
    throw new Error(
      `The request rate limit must permit at most ${DEFAULT_REQUEST_RATE_LIMIT} ` +
      `submissions per ${DEFAULT_REQUEST_RATE_WINDOW_MS} milliseconds`,
    );
  }
  const acceptedAt = [];
  return {
    consume() {
      const currentTime = now();
      while (acceptedAt.length > 0 && acceptedAt[0] <= currentTime - windowMs) {
        acceptedAt.shift();
      }
      if (acceptedAt.length >= max) {
        const waitMs = Math.max(1, acceptedAt[0] + windowMs - currentTime);
        return { accepted: false, retryAfterSeconds: Math.ceil(waitMs / 1000) };
      }
      acceptedAt.push(currentTime);
      return { accepted: true };
    },
  };
}

function readBoundedRequestBody(request, maximumBytes) {
  const contentLength = request.headers["content-length"];
  if (contentLength !== undefined) {
    if (!/^\d+$/u.test(contentLength)) {
      request.resume();
      throw new HTTPError(400, "invalid_content_length");
    }
    if (Number(contentLength) > maximumBytes) {
      request.resume();
      throw new HTTPError(413, "request_too_large");
    }
  }

  return new Promise((resolve, reject) => {
    const chunks = [];
    let byteCount = 0;
    let tooLarge = false;
    request.on("data", (chunk) => {
      byteCount += chunk.length;
      if (byteCount > maximumBytes) {
        tooLarge = true;
        return;
      }
      chunks.push(chunk);
    });
    request.on("end", () => {
      if (tooLarge) {
        reject(new HTTPError(413, "request_too_large"));
        return;
      }
      resolve(Buffer.concat(chunks));
    });
    request.on("aborted", () => reject(new HTTPError(400, "request_aborted")));
    request.on("error", reject);
  });
}

async function parseWorkshopRequest(request) {
  const contentEncoding = request.headers["content-encoding"];
  if (contentEncoding && contentEncoding.toLowerCase() !== "identity") {
    request.resume();
    throw new HTTPError(415, "unsupported_content_encoding");
  }
  const contentType = request.headers["content-type"];
  if (
    typeof contentType !== "string" ||
    !/^application\/json(?:\s*;|\s*$)/iu.test(contentType)
  ) {
    request.resume();
    throw new HTTPError(415, "unsupported_media_type");
  }

  const rawBody = await readBoundedRequestBody(request, MAX_REQUEST_BODY_BYTES);
  let body;
  try {
    body = JSON.parse(rawBody.toString("utf8"));
  } catch {
    throw new HTTPError(400, "invalid_json");
  }
  if (
    !body ||
    typeof body !== "object" ||
    Array.isArray(body) ||
    Object.keys(body).length !== 1 ||
    !Object.hasOwn(body, "itemId")
  ) {
    throw new HTTPError(400, "invalid_request");
  }
  try {
    return validateWorkshopItemId(body.itemId);
  } catch (error) {
    if (error instanceof RequestStoreError && error.code === "INVALID_ITEM_ID") {
      throw new HTTPError(400, "invalid_item_id");
    }
    throw error;
  }
}

function publicWorkshopRequest(itemId, availableItemIds) {
  return {
    itemId,
    available: availableItemIds.has(itemId),
    workshopURL: canonicalWorkshopURL(itemId),
  };
}

class Catalog {
  #digestCache;
  #maximumManifestBytes;
  #steamRoot;
  #refreshPromise;
  snapshot;

  constructor(steamRoot, {
    digestCache = new FileDigestCache(),
    maximumManifestBytes = MAX_ENCODED_MANIFEST_BYTES,
  } = {}) {
    if (
      !Number.isSafeInteger(maximumManifestBytes) ||
      maximumManifestBytes < MIN_ENCODED_MANIFEST_BYTES ||
      maximumManifestBytes > MAX_ENCODED_MANIFEST_BYTES
    ) {
      throw new Error(
        `maximumManifestBytes must be between ${MIN_ENCODED_MANIFEST_BYTES} and ` +
        `${MAX_ENCODED_MANIFEST_BYTES}`,
      );
    }
    this.#steamRoot = steamRoot;
    this.#digestCache = digestCache;
    this.#maximumManifestBytes = maximumManifestBytes;
  }

  async refresh() {
    if (this.#refreshPromise) return this.#refreshPromise;
    this.#refreshPromise = (async () => {
      const scan = await scanWorkshopLibrary(this.#steamRoot, {
        digestCache: this.#digestCache,
      });
      const generatedAt = new Date().toISOString();
      const bounded = buildBoundedManifest(scan, generatedAt, this.#maximumManifestBytes);
      const snapshot = {
        generatedAt,
        manifest: bounded.body,
        warnings: bounded.body.warnings,
        items: bounded.items,
        itemById: new Map(bounded.items.map((item) => [item.id, {
          ...item,
          allowedFilePaths: new Set(item.files.map((file) => file.path)),
        }])),
      };
      this.snapshot = snapshot;
      return snapshot;
    })();
    try {
      return await this.#refreshPromise;
    } finally {
      this.#refreshPromise = undefined;
    }
  }

  async current() {
    return this.snapshot ?? this.refresh();
  }
}

export function createCompanionServer({
  steamRoot,
  token,
  requestFile = defaultRequestFilePath(),
  maxQueuedRequests,
  requestRateLimit,
  now,
  digestCache,
  maximumManifestBytes,
  beforeDownloadOpen,
}) {
  validateToken(token);
  if (!steamRoot) throw new Error("steamRoot is required");
  const catalog = new Catalog(steamRoot, { digestCache, maximumManifestBytes });
  const requestStore = new WorkshopRequestStore({
    requestFile,
    maxRequests: maxQueuedRequests,
  });
  const requestRateLimiter = createRequestRateLimiter({
    ...requestRateLimit,
    ...(now ? { now } : {}),
  });

  const server = http.createServer((request, response) => {
    void handleRequest(request, response).catch((error) => {
      if (response.headersSent) {
        response.destroy(error);
        return;
      }
      if (error instanceof UnsafeFilesystemEntryError) {
        const status = error.code === "NOT_FOUND" ? 404 : error.code === "UNSAFE_PATH" ? 400 : 403;
        sendJSON(
          response,
          status,
          { error: status === 404 ? "not_found" : "unsafe_path" },
          {},
          request.method === "HEAD",
        );
        return;
      }
      if (error instanceof HTTPError) {
        sendJSON(
          response,
          error.statusCode,
          { error: error.code },
          error.headers,
          request.method === "HEAD",
        );
        return;
      }
      if (error instanceof RequestStoreError && error.code === "QUEUE_FULL") {
        sendJSON(response, 409, { error: "queue_full" }, {}, request.method === "HEAD");
        return;
      }
      if (error instanceof RequestStoreError && error.code === "STATE_LOCKED") {
        sendJSON(
          response,
          503,
          { error: "queue_busy" },
          { "Retry-After": "1" },
          request.method === "HEAD",
        );
        return;
      }
      if (error?.code === "ENOENT" || error?.code === "ENOTDIR") {
        sendJSON(response, 404, { error: "not_found" }, {}, request.method === "HEAD");
        return;
      }
      sendJSON(response, 500, { error: "internal_error" }, {}, request.method === "HEAD");
    });
  });

  async function handleRequest(request, response) {
    const method = request.method || "GET";
    if (!tokenMatches(request.headers.authorization, token)) {
      sendJSON(response, 401, { error: "unauthorized" }, {
        "WWW-Authenticate": 'Bearer realm="Keira Companion"',
      }, method === "HEAD");
      return;
    }

    const rawURL = request.url || "/";
    const rawPath = stripQuery(rawURL);
    if (rawPath === "/v1/health") {
      if (method !== "GET" && method !== "HEAD") {
        sendJSON(response, 405, { error: "method_not_allowed" }, { Allow: "GET, HEAD" });
        return;
      }
      sendJSON(
        response,
        200,
        { ok: true, protocolVersion: PROTOCOL_VERSION },
        {},
        method === "HEAD",
      );
      return;
    }

    if (rawPath === "/v1/manifest") {
      if (method !== "GET" && method !== "HEAD") {
        sendJSON(response, 405, { error: "method_not_allowed" }, { Allow: "GET, HEAD" });
        return;
      }
      const snapshot = await catalog.refresh();
      sendJSON(
        response,
        200,
        snapshot.manifest,
        {},
        method === "HEAD",
      );
      return;
    }

    if (rawPath === "/v1/requests") {
      if (rawURL !== rawPath) {
        sendJSON(response, 400, { error: "query_not_allowed" }, {}, method === "HEAD");
        return;
      }
      if (method === "GET" || method === "HEAD") {
        const [itemIds, snapshot] = await Promise.all([
          requestStore.list(),
          catalog.refresh(),
        ]);
        const availableItemIds = new Set(snapshot.items.map((item) => item.id));
        sendJSON(
          response,
          200,
          {
            protocolVersion: PROTOCOL_VERSION,
            appId: WALLPAPER_ENGINE_APP_ID,
            generatedAt: snapshot.generatedAt,
            requestCount: itemIds.length,
            requests: itemIds.map((itemId) =>
              publicWorkshopRequest(itemId, availableItemIds)),
          },
          {},
          method === "HEAD",
        );
        return;
      }
      if (method === "POST") {
        const rate = requestRateLimiter.consume();
        if (!rate.accepted) {
          request.resume();
          throw new HTTPError(429, "rate_limited", {
            "Retry-After": String(rate.retryAfterSeconds),
          });
        }
        const itemId = await parseWorkshopRequest(request);
        const snapshot = await catalog.refresh();
        const availableItemIds = new Set(snapshot.items.map((item) => item.id));
        const { created } = await requestStore.add(itemId, {
          prunableItemIds: availableItemIds,
        });
        const publicRequest = publicWorkshopRequest(itemId, availableItemIds);
        sendJSON(
          response,
          created ? 201 : 200,
          {
            protocolVersion: PROTOCOL_VERSION,
            appId: WALLPAPER_ENGINE_APP_ID,
            created,
            request: publicRequest,
          },
        );
        return;
      }
      sendJSON(
        response,
        405,
        { error: "method_not_allowed" },
        { Allow: "GET, HEAD, POST" },
        method === "HEAD",
      );
      return;
    }

    const downloadMatch = /^\/v1\/items\/(\d+)\/files\/(.+)$/u.exec(rawPath);
    if (!downloadMatch) {
      sendJSON(response, 404, { error: "not_found" });
      return;
    }
    if (method !== "GET" && method !== "HEAD") {
      sendJSON(response, 405, { error: "method_not_allowed" }, { Allow: "GET, HEAD" });
      return;
    }

    let snapshot = await catalog.current();
    let item = snapshot.itemById.get(downloadMatch[1]);
    if (!item) {
      snapshot = await catalog.refresh();
      item = snapshot.itemById.get(downloadMatch[1]);
    }
    if (!item) {
      sendJSON(response, 404, { error: "not_found" });
      return;
    }

    const segments = decodeProtocolPath(downloadMatch[2]);
    if (!item.allowedFilePaths.has(segments.join("/"))) {
      sendJSON(response, 404, { error: "not_found" }, {}, method === "HEAD");
      return;
    }
    const { absolutePath, handle, info } = await resolveRegularFile(item.root, segments, {
      trustedRoot: item.trustedRoot,
      beforeOpen: beforeDownloadOpen,
    });
    let streamOwnsHandle = false;
    try {
      const etag = `"${createHash("sha256")
        .update(`${item.manifestId}:${segments.join("/")}:${info.size}:${info.mtimeMs}`)
        .digest("base64url")}"`;
      if (request.headers["if-none-match"] === etag) {
        response.writeHead(304, { ETag: etag, "Cache-Control": "private, no-cache" });
        response.end();
        return;
      }

      const range = parseRange(request.headers.range, info.size);
      if (range === false) {
        response.writeHead(416, { "Content-Range": `bytes */${info.size}` });
        response.end();
        return;
      }
      const start = range?.start ?? 0;
      const end = range?.end ?? Math.max(0, info.size - 1);
      const contentLength = info.size === 0 ? 0 : end - start + 1;
      const headers = {
        "Content-Type": contentType(absolutePath),
        "Content-Length": contentLength,
        "Accept-Ranges": "bytes",
        "Cache-Control": "private, no-cache",
        "X-Content-Type-Options": "nosniff",
        ETag: etag,
      };
      if (range) headers["Content-Range"] = `bytes ${start}-${end}/${info.size}`;
      response.writeHead(range ? 206 : 200, headers);
      if (method === "HEAD" || info.size === 0) {
        response.end();
        return;
      }

      const stream = handle.createReadStream({ start, end, autoClose: true });
      streamOwnsHandle = true;
      await pipeline(stream, response);
    } finally {
      if (!streamOwnsHandle) await handle.close();
    }
  }

  return {
    server,
    refresh: () => catalog.refresh(),
    async listen({ host = "127.0.0.1", port = 43196 } = {}) {
      await catalog.refresh();
      await new Promise((resolve, reject) => {
        const onError = (error) => {
          server.off("listening", onListening);
          reject(error);
        };
        const onListening = () => {
          server.off("error", onError);
          resolve();
        };
        server.once("error", onError);
        server.once("listening", onListening);
        server.listen(port, host);
      });
      return server.address();
    },
    close() {
      if (!server.listening) return Promise.resolve();
      return new Promise((resolve, reject) => server.close((error) =>
        error ? reject(error) : resolve()));
    },
  };
}
