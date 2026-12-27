import Foundation
import KeiraSteamArchive

/// One short-lived TLS connection, with one outstanding request at a time.
/// No Steam client files, browser cookies, password login or game session.
actor SteamConnection {
    private typealias P = SteamMessage
    private static let version: UInt64 = 65581
    private static let macOS: Int32 = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 ? -67 : -69
    private let socket: URLSessionWebSocketTask
    private var identity = Data()
    private var cell: UInt64 = 0

    private init(socket: URLSessionWebSocketTask) {
        self.socket = socket
        socket.maximumMessageSize = 8 << 20
        socket.resume()
    }

    nonisolated func close() { socket.cancel(with: .goingAway, reason: nil) }

    static func endpoint(_ address: String) -> URL? {
        guard address.wholeMatch(of: /[a-z0-9-]+\.steamserver\.net:443/) != nil else { return nil }
        return URL(string: "wss://\(address)/cmsocket/")
    }

    static func connect(using session: URLSession) async throws -> SteamConnection {
        struct Directory: Decodable {
            struct Response: Decodable {
                struct Server: Decodable { let endpoint: String }
                let serverlist: [Server]
            }
            let response: Response
        }
        let url = URL(string: "https://api.steampowered.com/ISteamDirectory/GetCMListForConnect/v1/?cellid=0&cmtype=websockets")!
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 256 * 1024 else {
            throw WorkshopDownloadError.failed
        }
        let list = try JSONDecoder().decode(Directory.self, from: data).response.serverlist
        for url in list.compactMap({ endpoint($0.endpoint) }).prefix(3) {
            try Task.checkCancellation()
            let client = SteamConnection(socket: session.webSocketTask(with: url))
            do {
                try await client.send(9805, body: P.uint(1, version)) // ClientHello
                return client
            } catch { client.close() }
        }
        throw WorkshopDownloadError.failed
    }

    private func send(_ type: UInt32, header: Data = Data(), body: Data) async throws {
        let fields = identity + header
        let frame = P.fixed(type | 0x80000000) + P.fixed(UInt32(fields.count)) + fields + body
        try await socket.send(.data(frame))
    }

    private struct Reply {
        let header: SteamMessage
        let body: SteamMessage
    }

    private static func reply(in frame: Data, type: UInt32, job: UInt64?, multi: Bool = true) throws -> Reply? {
        var input = SteamReader(frame)
        let message = try input.fixed(UInt32.self)
        guard message & 0x80000000 != 0 else { return nil }
        let kind = message & 0x7fffffff
        guard kind == type || kind == 1 || kind == 757 else { return nil }
        if kind == 757 { throw WorkshopDownloadError.signIn } // ClientLoggedOff
        let header = try SteamMessage(input.take(UInt64(input.fixed(UInt32.self))))
        if kind == 1 { // CMsgMulti contains length-prefixed CM frames.
            guard multi else { throw WorkshopDownloadError.invalid }
            let batch = try SteamMessage(input.bytes)
            let size = batch.number(1)
            guard size <= 16 << 20 else { throw WorkshopDownloadError.tooLarge }
            let data = try batch.bytes(2)
            var records = try SteamReader(size == 0 ? data : data.steamExpanded(SteamGZip, limit: Int(size)))
            while !records.bytes.isEmpty {
                let packet = try records.take(UInt64(records.fixed(UInt32.self)))
                if let response = try reply(in: packet, type: type, job: job, multi: false) { return response }
            }
            return nil
        }
        guard job == nil || header.number(11) == job else { return nil }
        return try Reply(header: header, body: SteamMessage(input.bytes))
    }

    private func request(_ type: UInt32, expecting response: UInt32, method: String? = nil,
                         body: Data) async throws -> Reply {
        let job = type == 5514 ? nil : UInt64.random(in: 1..<UInt64.max)
        var header = job.map { P.id(10, $0) } ?? Data()
        if let method { header += P.string(12, method + "#1") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(25))
        let timeout = Task { [socket] in
            try await Task.sleep(until: deadline, clock: .continuous)
            socket.cancel()
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try await send(type, header: header, body: body)
            do {
                while case .data(let frame) = try await socket.receive() {
                    try Task.checkCancellation()
                    if let result = try Self.reply(in: frame, type: response, job: job) { return result }
                }
            } catch {
                try Task.checkCancellation()
                if ContinuousClock.now >= deadline { throw WorkshopDownloadError.timeout }
                throw error
            }
            throw WorkshopDownloadError.failed
        } onCancel: { [socket] in socket.cancel() }
    }

    private func call(_ method: String, _ body: Data) async throws -> SteamMessage {
        let reply = try await request(identity.isEmpty ? 9804 : 151, expecting: 147, method: method, body: body)
        switch reply.header.number(13) {
        case 1: return reply.body
        case 84: throw SteamWorkshopAPIError.rateLimited
        case 15: throw WorkshopDownloadError.license
        case 5, 63, 65, 87: throw WorkshopDownloadError.signIn
        default: throw WorkshopDownloadError.failed
        }
    }

    func subscription(_ request: SteamSubscriptionRequest) async throws -> SteamMessage {
        guard !identity.isEmpty else { throw WorkshopDownloadError.signIn }
        return try await call(request.method, request.body)
    }

    struct Login: Sendable {
        let name: String
        let token: Data
    }

    static func isChallenge(_ url: String) -> Bool {
        url.wholeMatch(of: /https:\/\/s\.team\/q\/[0-9]{1,3}\/[0-9]{1,20}/) != nil
    }

    func authorize(show: @Sendable (String) async -> Void) async throws -> Login {
        let device = P.string(1, "Keira on Mac") + P.uint(2, 1) + P.uint(3, UInt64(bitPattern: Int64(Self.macOS)))
        let challenge = try await call("Authentication.BeginAuthSessionViaQR", P.data(3, device) + P.string(4, "Client"))
        var client = challenge.number(1)
        let requestID = try challenge.bytes(3)
        let interval = Float(bitPattern: UInt32(truncatingIfNeeded: challenge.number(4)))
        guard client != 0, !requestID.isEmpty, (0.1...30).contains(interval) else { throw WorkshopDownloadError.signIn }
        let deadline = ContinuousClock.now.advanced(by: .seconds(180))
        var url = try challenge.text(2)
        while ContinuousClock.now < deadline {
            if !url.isEmpty {
                guard Self.isChallenge(url) else {
                    throw WorkshopDownloadError.signIn
                }
                await show(url)
            }
            try await Task.sleep(for: .seconds(Double(interval)))
            let poll = try await call("Authentication.PollAuthSessionStatus", P.uint(1, client) + P.data(2, requestID))
            if let token = try? poll.bytes(3), !token.isEmpty {
                let name = try poll.text(6)
                guard WorkshopSteamSession.validName(name), token.count <= 4096 else { throw WorkshopDownloadError.signIn }
                return Login(name: name, token: token)
            }
            if poll.number(1) != 0 { client = poll.number(1) }
            url = (try? poll.text(2)) ?? ""
        }
        throw WorkshopDownloadError.timeout
    }

    func logOn(_ login: Login) async throws {
        // A distinct login ID avoids replacing the user's desktop Steam session.
        let loginID = UInt32.random(in: 1...UInt32.max)
        let address = Data([13]) + P.fixed(loginID) // CMsgIPAddress.v4
        let platform = UInt64(UInt32(bitPattern: Self.macOS))
        var body = P.uint(1, Self.version) + P.uint(2, UInt64(loginID))
        body += P.uint(5, 1771) + P.string(6, "english")
        body += P.uint(7, platform) + P.uint(8, 1) + P.data(11, address)
        body += P.string(50, login.name) + P.string(96, "Keira on Mac") + P.data(108, login.token)
        identity = P.id(1, 0x0110000100000000) + P.uint(2, 0) // individual desktop
        let reply = try await request(5514, expecting: 751, body: body)
        guard reply.body.number(1) == 1, reply.header.number(1) != 0, reply.header.number(2) != 0 else {
            throw WorkshopDownloadError.signIn
        }
        identity = P.id(1, reply.header.number(1)) + P.uint(2, reply.header.number(2))
        cell = reply.body.number(7)
    }
}

enum SteamDepot: UInt64 {
    case workshop = 431960
    case assets = 431961
}

extension SteamConnection {
    private static var app: UInt64 { SteamDepot.workshop.rawValue }

    func depotKey(_ depot: SteamDepot) async throws -> Data {
        let reply = try await request(5438, expecting: 5439,
                                      body: P.uint(1, depot.rawValue) + P.uint(2, Self.app)).body
        guard reply.number(1) == 1 else { throw WorkshopDownloadError.license }
        let key = try reply.bytes(3)
        guard reply.number(2) == depot.rawValue, key.count == 32 else { throw WorkshopDownloadError.invalid }
        return key
    }

    // PICS returns the public Windows build as a null-terminated text VDF.
    func assetsManifest() async throws -> UInt64 {
        let tokens = try await request(8905, expecting: 8906, body: P.uint(2, Self.app)).body
        var app = P.uint(1, Self.app)
        if let data = try? tokens.bytes(3) {
            let token = try P(data)
            guard token.number(1) == Self.app else { throw WorkshopDownloadError.invalid }
            app += P.uint(2, token.number(2))
        }
        let response = try await request(8903, expecting: 8904, body: P.data(2, app) + P.uint(7, 1)).body
        let info = try P(response.bytes(1))
        guard info.number(1) == Self.app,
              let source = String(data: try info.bytes(5).prefix(while: { $0 != 0 }), encoding: .utf8),
              let depots = try VDFParser().parse(source)["appinfo"]?["depots"],
              let gid = depots["431961"]?["manifests"]?["public"]?["gid"]?.stringValue.flatMap(UInt64.init),
              gid > 0 else { throw WorkshopDownloadError.assets }
        return gid
    }

    func requestCode(for manifest: UInt64, depot: SteamDepot) async throws -> UInt64 {
        let body = P.uint(1, Self.app) + P.uint(2, depot.rawValue) + P.uint(3, manifest)
        let code = try await call("ContentServerDirectory.GetManifestRequestCode", body).number(1)
        guard code != 0 else { throw WorkshopDownloadError.license }
        return code
    }

    func servers() async throws -> [String] {
        let reply = try await call("ContentServerDirectory.GetServersForSteamPipe", P.uint(1, cell) + P.uint(2, 40))
        let hosts = try reply.all(1).compactMap { data -> String? in
            let entry = try P(data)
            guard entry.number(10) == 0, (try? entry.text(12)) != "none",
                  let host = try? entry.text(8), host.wholeMatch(of: /[a-z0-9-]+\.steamcontent\.com/) != nil
            else { return nil }
            return host
        }
        guard !hosts.isEmpty else { throw WorkshopDownloadError.failed }
        return Array(hosts.prefix(4))
    }

    func token(for host: String, depot: SteamDepot) async throws -> String {
        let body = P.uint(1, depot.rawValue) + P.string(2, host) + P.uint(3, Self.app)
        return try await call("ContentServerDirectory.GetCDNAuthToken", body).text(1)
    }
}
