#if DEBUG
import Darwin
import Foundation
import Network

enum NativeCompanionServiceState: Equatable, Sendable {
    case stopped
    case starting
    case ready(port: UInt16)
    case waiting(String)
    case failed(String)
}

enum CompanionHostRequestEvent: Equatable, Sendable {
    case queued(String)
    case renderingStarted(String)
    case renditionPrepared(String)
    case preparationFailed(String, String)
    case automationCompleted(String, CompanionWorkshopRequestAutomationResult)
    case availabilityChanged(String, Bool)
    case transferProgress(String, Int64, Int64)
}

final class NativeCompanionService: @unchecked Sendable {
    typealias StateHandler = @MainActor @Sendable (NativeCompanionServiceState) -> Void
    typealias RequestEventHandler = @MainActor @Sendable (CompanionHostRequestEvent) -> Void

    private let token: String
    private let displayName: String
    private let bonjourServiceName: String
    private let catalog: NativeCompanionCatalog
    private let requestStore: CompanionHostRequestStore
    private let requestProcessor: CompanionWorkshopRequestProcessor
    private let submissionRateLimiter = CompanionHostSubmissionRateLimiter()
    private let preparationJobs = CompanionPreparationJobs()
    private let stateHandler: StateHandler
    private let requestEventHandler: RequestEventHandler
    private let listenerQueue = DispatchQueue(label: "com.keiraengine.keira.companion-listener")
    private let preferredPort: UInt16
    private let advertisesBonjour: Bool
    private var listener: NWListener?
    private var activeConnections: [UUID: NWConnection] = [:]
    private var didFallBackToDynamicPort = false

    init(
        token: String,
        displayName: String,
        preferredPort: UInt16 = 43_196,
        projectProvider: @escaping NativeCompanionCatalog.ProjectProvider,
        mobileRenditionProvider: NativeCompanionCatalog.MobileRenditionProvider? = nil,
        mobilePreviewProvider: NativeCompanionCatalog.MobilePreviewProvider? = nil,
        requestStore: CompanionHostRequestStore = CompanionHostRequestStore(),
        requestProcessor: CompanionWorkshopRequestProcessor = CompanionWorkshopRequestProcessor(),
        advertisesBonjour: Bool = true,
        requestEventHandler: @escaping RequestEventHandler = { _ in },
        stateHandler: @escaping StateHandler
    ) {
        self.token = token
        self.displayName = CompanionPairingContract.boundedDisplayName(displayName) ?? "Keira"
        bonjourServiceName = CompanionPairingContract.bonjourServiceInstanceName(displayName)
        self.preferredPort = preferredPort
        catalog = NativeCompanionCatalog(
            projectProvider: projectProvider,
            mobileRenditionProvider: mobileRenditionProvider,
            mobilePreviewProvider: mobilePreviewProvider
        )
        self.requestStore = requestStore
        self.requestProcessor = requestProcessor
        self.advertisesBonjour = advertisesBonjour
        self.requestEventHandler = requestEventHandler
        self.stateHandler = stateHandler
    }

    func start() {
        listenerQueue.async { [weak self] in
            guard let self, self.listener == nil else { return }
            self.didFallBackToDynamicPort = false
            self.startListener(port: NWEndpoint.Port(rawValue: self.preferredPort) ?? .any)
        }
    }

    func stop() {
        Task { await preparationJobs.stop() }
        // The owning controller intentionally releases its service reference
        // immediately. Retain through the queued shutdown so the listener and
        // every in-flight transfer are still guaranteed to close.
        listenerQueue.async {
            self.listener?.cancel()
            self.listener = nil
            let connections = self.activeConnections.values
            self.activeConnections.removeAll()
            for connection in connections { connection.cancel() }
            self.publish(.stopped)
        }
    }

    private func startListener(port: NWEndpoint.Port) {
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: port)
            listener.newConnectionLimit = 64
            if advertisesBonjour {
                listener.service = NWListener.Service(
                    name: bonjourServiceName,
                    type: CompanionPairingContract.bonjourServiceType,
                    domain: nil,
                    txtRecord: NWTXTRecord(
                        CompanionPairingContract.bonjourTXTRecord(displayName: displayName)
                    )
                )
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else {
                    connection.cancel()
                    return
                }
                let identifier = UUID()
                self.activeConnections[identifier] = connection
                NativeCompanionHTTPConnection(
                    connection: connection,
                    service: self
                ) { [weak self] in
                    self?.listenerQueue.async { [weak self] in
                        self?.activeConnections.removeValue(forKey: identifier)
                    }
                }.start()
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener else { return }
                self.listenerQueue.async {
                    self.handle(state: state, listener: listener)
                }
            }
            self.listener = listener
            publish(.starting)
            listener.start(queue: listenerQueue)
        } catch {
            publish(.failed(error.localizedDescription))
        }
    }

    private func handle(state: NWListener.State, listener: NWListener) {
        guard self.listener === listener else { return }
        switch state {
        case .setup:
            publish(.starting)
        case .waiting(let error):
            publish(.waiting(error.localizedDescription))
        case .ready:
            guard let port = listener.port?.rawValue else {
                publish(.failed("The local listener did not receive a TCP port."))
                return
            }
            publish(.ready(port: port))
        case .failed(let error):
            listener.cancel()
            self.listener = nil
            if !didFallBackToDynamicPort {
                didFallBackToDynamicPort = true
                startListener(port: .any)
            } else {
                publish(.failed(error.localizedDescription))
            }
        case .cancelled:
            if self.listener === listener {
                self.listener = nil
                publish(.stopped)
            }
        @unknown default:
            publish(.failed("The local networking service entered an unknown state."))
        }
    }

    private func publish(_ state: NativeCompanionServiceState) {
        Task { @MainActor [stateHandler] in stateHandler(state) }
    }

    fileprivate func route(_ request: NativeHTTPRequest) async -> NativeHTTPResponse {
        guard Self.tokenMatches(request.headers["authorization"], expected: token) else {
            return .json(
                status: 401,
                object: ["error": "unauthorized"],
                extraHeaders: ["WWW-Authenticate": "Bearer realm=\"Keira Companion\""],
                isHead: request.method == "HEAD"
            )
        }
        guard !request.target.contains("?") else {
            return .error(status: 400, code: "query_not_allowed", isHead: request.method == "HEAD")
        }

        switch request.target {
        case "/v1/health":
            guard request.method == "GET" || request.method == "HEAD" else {
                return .methodNotAllowed("GET, HEAD", isHead: request.method == "HEAD")
            }
            return .json(
                status: 200,
                object: [
                    "ok": true,
                    "protocolVersion": CompanionPairingContract.protocolVersion,
                    "appId": CompanionPairingContract.wallpaperEngineAppID,
                ],
                isHead: request.method == "HEAD"
            )
        case "/v1/manifest":
            guard request.method == "GET" || request.method == "HEAD" else {
                return .methodNotAllowed("GET, HEAD", isHead: request.method == "HEAD")
            }
            do {
                let snapshot = try await catalog.servingSnapshot()
                return .data(
                    status: 200,
                    contentType: "application/json; charset=utf-8",
                    body: snapshot.manifestData,
                    isHead: request.method == "HEAD"
                )
            } catch {
                return .error(status: 500, code: "catalog_unavailable", isHead: request.method == "HEAD")
            }
        case "/v1/requests":
            return await routeWorkshopRequest(request)
        case "/v1/renditions/preview":
            return await routeMobilePreview(request)
        default:
            return await routeFile(request)
        }
    }

    private func routeMobilePreview(_ request: NativeHTTPRequest) async -> NativeHTTPResponse {
        guard request.method == "POST" else {
            return .methodNotAllowed("POST", isHead: request.method == "HEAD")
        }
        if let retryAfter = await submissionRateLimiter.consume() {
            return .json(
                status: 429,
                object: ["error": "rate_limited"],
                extraHeaders: ["Retry-After": String(retryAfter)]
            )
        }
        guard request.headers["content-encoding"]?.lowercased() ?? "identity" == "identity" else {
            return .error(status: 415, code: "unsupported_content_encoding")
        }
        let mediaType = request.headers["content-type"]?
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard mediaType == "application/json" else {
            return .error(status: 415, code: "unsupported_media_type")
        }
        guard request.body.count <= NativeHTTPRequest.maximumBodyBytes,
              let object = try? JSONSerialization.jsonObject(with: request.body),
              let object = object as? [String: Any],
              object.count == 1,
              let itemID = object["itemId"] as? String,
              Self.isCanonicalUInt64(itemID) else {
            return .error(status: 400, code: "invalid_request")
        }
        do {
            guard let data = try await catalog.mobilePreview(itemID: itemID) else {
                return .error(status: 404, code: "preview_unavailable")
            }
            return .data(
                status: 200,
                contentType: "image/jpeg",
                body: data,
                extraHeaders: ["Cache-Control": "no-store"]
            )
        } catch {
            return .error(status: 500, code: "preview_render_failed")
        }
    }

    private func routeWorkshopRequest(_ request: NativeHTTPRequest) async -> NativeHTTPResponse {
        guard request.method == "GET" || request.method == "HEAD" || request.method == "POST" else {
            return .methodNotAllowed("GET, HEAD, POST", isHead: request.method == "HEAD")
        }

        if request.method == "POST" {
            if let retryAfter = await submissionRateLimiter.consume() {
                return .json(
                    status: 429,
                    object: ["error": "rate_limited"],
                    extraHeaders: ["Retry-After": String(retryAfter)]
                )
            }
            guard request.headers["content-encoding"]?.lowercased() ?? "identity" == "identity" else {
                return .error(status: 415, code: "unsupported_content_encoding")
            }
            let mediaType = request.headers["content-type"]?
                .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard mediaType == "application/json" else {
                return .error(status: 415, code: "unsupported_media_type")
            }
            guard request.body.count <= NativeHTTPRequest.maximumBodyBytes,
                  let object = try? JSONSerialization.jsonObject(with: request.body),
                  let object = object as? [String: Any],
                  object.count == 1,
                  let itemID = object["itemId"] as? String,
                  Self.isCanonicalUInt64(itemID) else {
                return .error(status: 400, code: "invalid_request")
            }
            do {
                if request.headers["prefer"] == "respond-async" {
                    let snapshot = try await catalog.servingSnapshot()
                    let created = try await requestStore.add(
                        itemID, availableItemIDs: snapshot.availableItemIDs
                    )
                    let jobs = preparationJobs
                    let catalog = self.catalog
                    let processor = requestProcessor
                    let handler = requestEventHandler
                    let status = await jobs.submit(itemID, operation: {
                        let prepared = try await catalog.prepare(itemID: itemID) { _ in
                            await jobs.setPhase(itemID, .rendering)
                            await handler(.renderingStarted(itemID))
                        }
                        let available = prepared.availableItemIDs.contains(itemID)
                        if available { await handler(.renditionPrepared(itemID)) }
                        return available
                    }, waiting: {
                        await handler(.availabilityChanged(itemID, false))
                        let result = await processor.process(itemID: itemID)
                        await handler(.automationCompleted(itemID, result))
                    }, failed: { message in
                        await handler(.preparationFailed(itemID, message))
                    })
                    if created { publishRequest(.queued(itemID)) }
                    return .json(status: 202, object: [
                        "protocolVersion": CompanionPairingContract.protocolVersion,
                        "appId": CompanionPairingContract.wallpaperEngineAppID,
                        "created": created,
                        "request": publicRequest(itemID, status: status),
                    ], extraHeaders: ["Retry-After": "1", "Preference-Applied": "respond-async"])
                }
                publishRequest(.queued(itemID))
                // Mobile-ready assets are intentionally built only for the
                // wallpaper the person selected on their phone.
                let snapshot = try await catalog.prepare(itemID: itemID) { [weak self] phase in
                    guard phase == .rendering else { return }
                    self?.publishRequest(.renderingStarted(itemID))
                }
                let isAvailable = snapshot.availableItemIDs.contains(itemID)
                if isAvailable {
                    publishRequest(.renditionPrepared(itemID))
                }
                let created: Bool
                do {
                    created = try await requestStore.add(
                        itemID,
                        availableItemIDs: snapshot.availableItemIDs
                    )
                } catch CompanionHostRequestStoreError.queueFull {
                    return .error(status: 409, code: "queue_full")
                }
                publishRequest(.availabilityChanged(
                    itemID,
                    isAvailable
                ))
                if !isAvailable {
                    let requestProcessor = self.requestProcessor
                    let requestEventHandler = self.requestEventHandler
                    Task {
                        let result = await requestProcessor.process(itemID: itemID)
                        await requestEventHandler(.automationCompleted(itemID, result))
                    }
                }
                return .json(
                    status: created ? 201 : 200,
                    object: [
                        "protocolVersion": CompanionPairingContract.protocolVersion,
                        "appId": CompanionPairingContract.wallpaperEngineAppID,
                        "created": created,
                        "request": publicRequest(
                            itemID,
                            available: isAvailable
                        ),
                    ]
                )
            } catch {
                publishRequest(.preparationFailed(itemID, error.localizedDescription))
                return .error(status: 500, code: "internal_error")
            }
        }

        do {
            let snapshot = try await catalog.servingSnapshot()
            let itemIDs = try await requestStore.list()
            var records: [[String: Any]] = []
            for itemID in itemIDs {
                if let status = await preparationJobs.status(itemID) {
                    records.append(publicRequest(itemID, status: status))
                } else {
                    records.append(publicRequest(itemID, available: snapshot.availableItemIDs.contains(itemID)))
                    publishRequest(.availabilityChanged(itemID, snapshot.availableItemIDs.contains(itemID)))
                }
            }
            return .json(
                status: 200,
                object: [
                    "protocolVersion": CompanionPairingContract.protocolVersion,
                    "appId": CompanionPairingContract.wallpaperEngineAppID,
                    "generatedAt": snapshot.generatedAt,
                    "requestCount": itemIDs.count,
                    "requests": records,
                ],
                isHead: request.method == "HEAD"
            )
        } catch {
            return .error(status: 500, code: "internal_error", isHead: request.method == "HEAD")
        }
    }

    private func routeFile(_ request: NativeHTTPRequest) async -> NativeHTTPResponse {
        guard request.method == "GET" || request.method == "HEAD" else {
            return .methodNotAllowed("GET, HEAD", isHead: request.method == "HEAD")
        }
        guard request.target.hasPrefix("/v1/items/") else {
            return .error(status: 404, code: "not_found", isHead: request.method == "HEAD")
        }
        do {
            var snapshot = try await catalog.current()
            if snapshot.itemFilesByDownloadPath[request.target] == nil {
                snapshot = try await catalog.refresh()
            }
            guard let file = snapshot.itemFilesByDownloadPath[request.target] else {
                return .error(status: 404, code: "not_found", isHead: request.method == "HEAD")
            }
            let etag = "\"\(file.sha256)\""
            if request.headers["if-none-match"] == etag {
                return .empty(status: 304, headers: ["ETag": etag])
            }
            if let inlineData = file.inlineData {
                guard request.headers["range"] == nil else {
                    return .empty(
                        status: 416,
                        headers: ["Content-Range": "bytes */\(inlineData.count)"]
                    )
                }
                return .data(
                    status: 200,
                    contentType: Self.contentType(file.relativePath),
                    body: inlineData,
                    extraHeaders: ["ETag": etag],
                    isHead: request.method == "HEAD"
                )
            }
            if let rangeHeader = request.headers["range"] {
                guard let range = Self.parseRange(rangeHeader, size: file.sizeBytes) else {
                    return .empty(
                        status: 416,
                        headers: ["Content-Range": "bytes */\(file.sizeBytes)"]
                    )
                }
                let length = range.end - range.start + 1
                return .file(
                    status: 206,
                    snapshot: file,
                    start: range.start,
                    length: length,
                    contentType: Self.contentType(file.relativePath),
                extraHeaders: [
                    "Accept-Ranges": "bytes",
                    "ETag": etag,
                    "Content-Range": "bytes \(range.start)-\(range.end)/\(file.sizeBytes)",
                ],
                    reportsProgress: request.headers["x-keira-transfer"] == "import",
                    isHead: request.method == "HEAD"
                )
            }
            return .file(
                status: 200,
                snapshot: file,
                start: 0,
                length: file.sizeBytes,
                contentType: Self.contentType(file.relativePath),
                extraHeaders: [
                    "Accept-Ranges": "bytes",
                    "ETag": etag,
                ],
                reportsProgress: request.headers["x-keira-transfer"] == "import",
                isHead: request.method == "HEAD"
            )
        } catch {
            return .error(status: 403, code: "unsafe_path", isHead: request.method == "HEAD")
        }
    }

    private func publicRequest(_ itemID: String, available: Bool) -> [String: Any] {
        [
            "itemId": itemID,
            "available": available,
            "workshopURL": "https://steamcommunity.com/sharedfiles/filedetails/?id=\(itemID)",
        ]
    }

    private func publicRequest(_ itemID: String, status: CompanionPreparationJobs.Status) -> [String: Any] {
        var record = publicRequest(itemID, available: status.phase == .available)
        record["state"] = status.phase.rawValue
        if let message = status.message { record["message"] = message }
        return record
    }

    private func publishRequest(_ event: CompanionHostRequestEvent) {
        Task { @MainActor [requestEventHandler] in requestEventHandler(event) }
    }

    fileprivate func publishTransfer(itemID: String, completed: Int64, total: Int64) {
        publishRequest(.transferProgress(itemID, completed, total))
    }

    private static func tokenMatches(_ header: String?, expected: String) -> Bool {
        guard let header, header.hasPrefix("Bearer ") else { return false }
        let supplied = Array(header.dropFirst("Bearer ".count).utf8)
        let expected = Array(expected.utf8)
        guard supplied.count == expected.count else { return false }
        var difference: UInt8 = 0
        for index in expected.indices { difference |= supplied[index] ^ expected[index] }
        return difference == 0
    }

    private static func isCanonicalUInt64(_ value: String) -> Bool {
        !value.isEmpty
            && value.first != "0"
            && value.count <= 20
            && value.allSatisfy(\.isNumber)
            && UInt64(value) != nil
    }

    private static func parseRange(_ value: String, size: Int64) -> (start: Int64, end: Int64)? {
        guard value.hasPrefix("bytes="), size > 0 else { return nil }
        let bounds = value.dropFirst("bytes=".count).split(
            separator: "-",
            omittingEmptySubsequences: false
        )
        guard bounds.count == 2 else { return nil }
        if bounds[0].isEmpty {
            guard let suffix = Int64(bounds[1]), suffix > 0 else { return nil }
            return (max(0, size - suffix), size - 1)
        }
        guard let start = Int64(bounds[0]), start >= 0, start < size else { return nil }
        let end: Int64
        if bounds[1].isEmpty {
            end = size - 1
        } else {
            guard let suppliedEnd = Int64(bounds[1]), suppliedEnd >= start else { return nil }
            end = min(suppliedEnd, size - 1)
        }
        return (start, end)
    }

    private static func contentType(_ path: String) -> String {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "json": "application/json"
        case "html", "htm": "text/html; charset=utf-8"
        case "js": "text/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "mp4": "video/mp4"
        case "webm": "video/webm"
        case "mp3": "audio/mpeg"
        case "ogg": "audio/ogg"
        default: "application/octet-stream"
        }
    }
}

private actor CompanionHostSubmissionRateLimiter {
    private static let maximumSubmissions = 30
    private static let window: TimeInterval = 60
    private var acceptedAt: [TimeInterval] = []

    /// Returns a Retry-After value when the authenticated submission is over
    /// the bounded protocol-v1 rate, otherwise consumes one slot.
    func consume(now: TimeInterval = Date().timeIntervalSince1970) -> Int? {
        acceptedAt.removeAll { $0 <= now - Self.window }
        guard acceptedAt.count < Self.maximumSubmissions else {
            let remaining = max(1, (acceptedAt[0] + Self.window - now).rounded(.up))
            return Int(remaining)
        }
        acceptedAt.append(now)
        return nil
    }
}

struct NativeHTTPRequest: Sendable {
    static let maximumHeaderBytes = 32 * 1_024
    static let maximumBodyBytes = 1_024

    let method: String
    let target: String
    let headers: [String: String]
    let body: Data

    static func parse(_ data: Data) throws -> NativeHTTPRequest? {
        let delimiter = Data("\r\n\r\n".utf8)
        guard let headerRange = data.range(of: delimiter) else {
            guard data.count <= maximumHeaderBytes else { throw NativeHTTPParseError.headersTooLarge }
            return nil
        }
        guard headerRange.lowerBound <= maximumHeaderBytes,
              let headerText = String(data: data[..<headerRange.lowerBound], encoding: .utf8) else {
            throw NativeHTTPParseError.invalidRequest
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { throw NativeHTTPParseError.invalidRequest }
        let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard requestParts.count == 3,
              requestParts[2] == "HTTP/1.1",
              requestParts[1].hasPrefix("/"),
              !requestParts[1].contains("#") else {
            throw NativeHTTPParseError.invalidRequest
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let separator = line.firstIndex(of: ":") else {
                throw NativeHTTPParseError.invalidRequest
            }
            let name = line[..<separator].lowercased()
            let value = line[line.index(after: separator)...]
                .trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty,
                  name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
                  headers[name] == nil,
                  value.unicodeScalars.allSatisfy({ scalar in
                      scalar.value == 0x09 || (0x20 ... 0x7E).contains(scalar.value)
                  }) else {
                throw NativeHTTPParseError.invalidRequest
            }
            headers[name] = value
        }
        guard headers["transfer-encoding"] == nil else {
            throw NativeHTTPParseError.invalidRequest
        }
        let contentLength: Int
        if let value = headers["content-length"] {
            guard !value.isEmpty,
                  value.allSatisfy(\.isNumber),
                  let parsed = Int(value),
                  parsed <= maximumBodyBytes else {
                throw value.allSatisfy(\.isNumber)
                    ? NativeHTTPParseError.bodyTooLarge
                    : NativeHTTPParseError.invalidRequest
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }
        let bodyStart = headerRange.upperBound
        guard data.count >= bodyStart + contentLength else { return nil }
        guard data.count == bodyStart + contentLength else {
            throw NativeHTTPParseError.invalidRequest
        }
        return NativeHTTPRequest(
            method: String(requestParts[0]),
            target: String(requestParts[1]),
            headers: headers,
            body: Data(data[bodyStart..<(bodyStart + contentLength)])
        )
    }
}

enum NativeHTTPParseError: Error {
    case invalidRequest
    case headersTooLarge
    case bodyTooLarge
}

enum NativeHTTPResponse: @unchecked Sendable {
    case data(
        status: Int,
        contentType: String,
        body: Data,
        extraHeaders: [String: String] = [:],
        isHead: Bool = false
    )
    case file(
        status: Int,
        snapshot: NativeCompanionFileSnapshot,
        start: Int64,
        length: Int64,
        contentType: String,
        extraHeaders: [String: String],
        reportsProgress: Bool,
        isHead: Bool
    )
    case empty(status: Int, headers: [String: String] = [:])

    static func json(
        status: Int,
        object: Any,
        extraHeaders: [String: String] = [:],
        isHead: Bool = false
    ) -> NativeHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
            .map { $0 + Data([0x0A]) } ?? Data("{\"error\":\"internal_error\"}\n".utf8)
        return .data(
            status: status,
            contentType: "application/json; charset=utf-8",
            body: data,
            extraHeaders: extraHeaders,
            isHead: isHead
        )
    }

    static func error(status: Int, code: String, isHead: Bool = false) -> NativeHTTPResponse {
        .json(status: status, object: ["error": code], isHead: isHead)
    }

    static func methodNotAllowed(_ allow: String, isHead: Bool) -> NativeHTTPResponse {
        .json(
            status: 405,
            object: ["error": "method_not_allowed"],
            extraHeaders: ["Allow": allow],
            isHead: isHead
        )
    }
}

private final class NativeCompanionHTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let service: NativeCompanionService
    private let queue = DispatchQueue(label: "com.keiraengine.keira.companion-connection")
    private var receivedData = Data()
    private var timeout: DispatchSourceTimer?
    private var retainedSelf: NativeCompanionHTTPConnection?
    private let onFinish: @Sendable () -> Void
    private var didFinish = false

    init(
        connection: NWConnection,
        service: NativeCompanionService,
        onFinish: @escaping @Sendable () -> Void
    ) {
        self.connection = connection
        self.service = service
        self.onFinish = onFinish
    }

    func start() {
        // NWConnection retains its callbacks, but the callbacks intentionally
        // capture us weakly. Hold the request handler until `finish()` closes
        // the one-request HTTP/1.1 connection.
        retainedSelf = self
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish() }
            if case .cancelled = state { self?.finish() }
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 15)
        timer.setEventHandler { [weak self] in self?.finish() }
        timeout = timer
        timer.resume()
        connection.start(queue: queue)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8 * 1_024) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.receivedData.append(data) }
            do {
                if let request = try NativeHTTPRequest.parse(self.receivedData) {
                    self.timeout?.cancel()
                    self.timeout = nil
                    Task { [weak self] in
                        guard let self else { return }
                        let response = await self.service.route(request)
                        self.queue.async { self.send(response) }
                    }
                    return
                }
            } catch NativeHTTPParseError.headersTooLarge {
                self.send(.error(status: 431, code: "headers_too_large"))
                return
            } catch NativeHTTPParseError.bodyTooLarge {
                self.send(.error(status: 413, code: "request_too_large"))
                return
            } catch {
                self.send(.error(status: 400, code: "invalid_request"))
                return
            }
            if isComplete || error != nil {
                self.finish()
            } else {
                self.receive()
            }
        }
    }

    private func send(_ response: NativeHTTPResponse) {
        switch response {
        case let .data(status, contentType, body, extraHeaders, isHead):
            let header = Self.responseHeader(
                status: status,
                contentType: contentType,
                contentLength: body.count,
                extraHeaders: extraHeaders
            )
            connection.send(
                content: header + (isHead ? Data() : body),
                completion: .contentProcessed { [weak self] _ in self?.finish() }
            )
        case let .empty(status, headers):
            connection.send(
                content: Self.responseHeader(
                    status: status,
                    contentType: nil,
                    contentLength: 0,
                    extraHeaders: headers
                ),
                completion: .contentProcessed { [weak self] _ in self?.finish() }
            )
        case let .file(
            status,
            snapshot,
            start,
            length,
            contentType,
            extraHeaders,
            reportsProgress,
            isHead
        ):
            do {
                let opened = try NativeCompanionFileAccess.openValidatedFile(snapshot)
                let header = Self.responseHeader(
                    status: status,
                    contentType: contentType,
                    contentLength: Int(length),
                    extraHeaders: extraHeaders
                )
                connection.send(content: header, completion: .contentProcessed { [weak self] error in
                    guard let self else {
                        Darwin.close(opened.descriptor)
                        return
                    }
                    guard error == nil, !isHead, length > 0 else {
                        Darwin.close(opened.descriptor)
                        self.finish()
                        return
                    }
                    if reportsProgress {
                        self.service.publishTransfer(
                            itemID: snapshot.itemID,
                            completed: snapshot.transferCompletedBeforeBytes + start,
                            total: snapshot.transferTotalBytes
                        )
                    }
                    self.stream(
                        descriptor: opened.descriptor,
                        offset: start,
                        remaining: length,
                        itemID: snapshot.itemID,
                        transferCompletedBefore: snapshot.transferCompletedBeforeBytes + start,
                        transferLength: length,
                        transferTotal: snapshot.transferTotalBytes,
                        reportsProgress: reportsProgress
                    )
                })
            } catch {
                send(.error(status: 403, code: "unsafe_path", isHead: isHead))
            }
        }
    }

    private func stream(
        descriptor: Int32,
        offset: Int64,
        remaining: Int64,
        itemID: String,
        transferCompletedBefore: Int64,
        transferLength: Int64,
        transferTotal: Int64,
        reportsProgress: Bool
    ) {
        let count = Int(min(remaining, 256 * 1_024))
        var buffer = [UInt8](repeating: 0, count: count)
        let bytesRead = buffer.withUnsafeMutableBytes {
            Darwin.pread(descriptor, $0.baseAddress, $0.count, off_t(offset))
        }
        guard bytesRead > 0 else {
            Darwin.close(descriptor)
            finish()
            return
        }
        let data = Data(buffer.prefix(bytesRead))
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else {
                Darwin.close(descriptor)
                return
            }
            guard error == nil else {
                Darwin.close(descriptor)
                self.finish()
                return
            }
            let nextRemaining = remaining - Int64(bytesRead)
            if reportsProgress {
                self.service.publishTransfer(
                    itemID: itemID,
                    completed: transferCompletedBefore + transferLength - nextRemaining,
                    total: transferTotal
                )
            }
            if nextRemaining == 0 {
                Darwin.close(descriptor)
                self.finish()
            } else {
                self.stream(
                    descriptor: descriptor,
                    offset: offset + Int64(bytesRead),
                    remaining: nextRemaining,
                    itemID: itemID,
                    transferCompletedBefore: transferCompletedBefore,
                    transferLength: transferLength,
                    transferTotal: transferTotal,
                    reportsProgress: reportsProgress
                )
            }
        })
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        timeout?.cancel()
        timeout = nil
        connection.cancel()
        onFinish()
        retainedSelf = nil
    }

    private static func responseHeader(
        status: Int,
        contentType: String?,
        contentLength: Int,
        extraHeaders: [String: String]
    ) -> Data {
        var lines = [
            "HTTP/1.1 \(status) \(reason(status))",
            "Content-Length: \(contentLength)",
            "Cache-Control: no-store",
            "X-Content-Type-Options: nosniff",
            "Connection: close",
        ]
        if let contentType { lines.append("Content-Type: \(contentType)") }
        for (name, value) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            lines.append("\(name): \(value)")
        }
        lines.append("")
        lines.append("")
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 201: "Created"
        case 206: "Partial Content"
        case 304: "Not Modified"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 413: "Content Too Large"
        case 415: "Unsupported Media Type"
        case 416: "Range Not Satisfiable"
        case 429: "Too Many Requests"
        case 431: "Request Header Fields Too Large"
        default: "Internal Server Error"
        }
    }
}
#endif
