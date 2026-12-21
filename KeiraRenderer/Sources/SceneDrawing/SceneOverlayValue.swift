// SPDX-License-Identifier: MIT

import Foundation

/// Values are copied when a frame is staged. Arrays cannot contain other
/// containers, host handles or references, even through indexed writes.
enum OverlayValue {
    case missing, bool(Bool), number(Double), text(String), vector(Vector)
    case list([OverlayValue]), date(Date), audio(Int), channel(String, Int), sound(String)
    case controls, event([String: OverlayValue])

    var truth: Bool {
        switch self {
        case .missing: false
        case .number(let n): n != 0 && !n.isNaN
        case .bool(let b): b
        case .text(let t): !t.isEmpty
        default: true
        }
    }

    var scalar: Double {
        switch self {
        case .bool(let b): b ? 1 : 0
        case .number(let n): n
        case .text(let t): t.isEmpty ? 0 : Double(t) ?? .nan
        case .date(let d): d.timeIntervalSince1970 * 1000
        case .missing: 0
        default: .nan
        }
    }

    var string: String {
        switch self {
        case .text(let s): return s
        case .number(let n):
            if let int = Int64(exactly: n) { return String(int) }
            if n.isNaN { return "NaN" }
            return String(n)
        case .bool(let b): return b ? "true" : "false"
        default: return "undefined"
        }
    }

    var isMissing: Bool {
        if case .missing = self { return true }
        return false
    }

    var isText: Bool {
        if case .text = self { return true }
        return false
    }

    func elementCost() throws -> Int {
        switch self {
        case .number, .bool, .missing, .vector: return 32
        case let .text(t): return 32 + t.utf8.count
        default: throw SceneDrawingError.unsupported("nested controller array")
        }
    }

    static func array(_ values: [Self]) throws -> Self {
        guard values.count <= 128, try values.reduce(0, { try $0 + $1.elementCost() }) <= 16_384 else {
            throw SceneDrawingError.budget("controller array")
        }
        return .list(values)
    }

    static func label(_ string: String) throws -> Self {
        guard string.utf8.count <= 4096 else { throw SceneDrawingError.budget("SceneScript text") }
        return .text(string)
    }

    func equal(to b: Self, strict: Bool) -> Bool {
        switch (self, b) {
        case (.missing, _), (_, .missing): return isMissing && b.isMissing
        case let (.text(x), .text(y)): return x == y
        case let (.bool(x), .bool(y)): return x == y
        case let (.number(x), .number(y)): return x == y
        default: return !strict && scalar == b.scalar
        }
    }

    func combine(_ op: String, _ b: Self) throws -> Self {
        switch op {
        case "==", "===": return .bool(equal(to: b, strict: op == "==="))
        case "!=", "!==": return .bool(!equal(to: b, strict: op == "!=="))
        case "+" where isText || b.isText: return try .label(string + b.string)
        case "+": return .number(scalar + b.scalar)
        case "-": return .number(scalar - b.scalar)
        case "*": return .number(scalar * b.scalar)
        case "/": return .number(scalar / b.scalar)
        case "%": return .number(scalar.truncatingRemainder(dividingBy: b.scalar))
        case "<": return .bool(scalar < b.scalar)
        case ">": return .bool(scalar > b.scalar)
        case "<=": return .bool(scalar <= b.scalar)
        case ">=": return .bool(scalar >= b.scalar)
        default: throw SceneDrawingError.unsupported("controller operator")
        }
    }

    func segment(_ args: [Self], relative: Bool) throws -> Self {
        guard case let .text(s) = self, (1...2).contains(args.count) else {
            throw SceneDrawingError.unsupported("controller substring")
        }
        let bytes = s.utf16
        let n = bytes.count
        func offset(_ value: Self) -> Int {
            let k = value.scalar
            if k.isNaN { return 0 }
            let index = Int(min(Double(n), max(-Double(n), k)))
            if relative && index < 0 { return index + n }
            return max(0, index)
        }
        var low = offset(args[0])
        var high = args.count == 2 ? offset(args[1]) : n
        if high < low {
            if relative { return .text("") }
            swap(&low, &high)
        }
        return try .label(String(decoding: bytes.dropFirst(low).prefix(high - low), as: UTF16.self))
    }
}

/// Inputs and tentative writes for a single overlay tick. Never expose a
/// host object, file, timer, network interface or a dynamic method lookup.
final class OverlayFrame {
    typealias Value = OverlayValue
    let budget = ScriptBudget()
    let time, delta: Double
    let date: Date
    let size: CGSize
    let cursor: CGPoint?
    let down: Bool
    let spectrum: [Float]
    var shared: [String: Value]
    var sounds = [String: Bool]()
    var seed: UInt64
    private var parts = [Date: DateComponents]()
    private var utc = [Date: DateComponents]()

    init(time: Double, delta: Double, date: Date, size: CGSize, cursor: CGPoint?, down: Bool,
         spectrum: [Float], shared: [String: Value], seed: UInt64) {
        self.time = time
        self.delta = delta
        self.date = date
        self.size = size
        self.cursor = cursor
        self.down = down && cursor != nil
        self.spectrum = spectrum
        self.shared = shared
        self.seed = seed
    }

    func audio(_ channel: String, _ count: Int, _ bin: Int) -> Value {
        guard spectrum.count == 128, (0..<count).contains(bin) else { return .number(0) }
        let group = 64 / count
        var sum = 0.0
        for i in (bin * group)..<((bin + 1) * group) {
            let a = Double(spectrum[i]), b = Double(spectrum[i + 64])
            sum += channel == "left" ? a : channel == "right" ? b : (a + b) / 2
        }
        return .number(sum / Double(group))
    }

    func calendarDate(_ args: [Value]) throws -> Value {
        if args.isEmpty { return .date(date) }
        guard args.count == 3, let y = Int(exactly: args[0].scalar), (1...9999).contains(y),
              let m = Int(exactly: args[1].scalar), (-12...23).contains(m),
              let d = Int(exactly: args[2].scalar), (0...366).contains(d) else { return .missing }
        let calendar = Calendar(identifier: .gregorian)
        guard let result = calendar.date(from: DateComponents(year: y, month: m + 1, day: d)) else { return .missing }
        return .date(result)
    }

    func component(_ key: String, _ date: Date) throws -> Value {
        let zulu = key.hasPrefix("getUTC")
        let components: DateComponents
        if let cached = zulu ? utc[date] : parts[date] {
            components = cached
        } else {
            guard parts.count + utc.count < 128 else { throw SceneDrawingError.budget("controller dates") }
            var cal = Calendar(identifier: .gregorian)
            if zulu { cal.timeZone = .gmt }
            components = cal.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second, .nanosecond], from: date)
            if zulu { utc[date] = components } else { parts[date] = components }
        }
        let n: Int
        switch key {
        case "getMonth", "getUTCMonth": n = (components.month ?? 1) - 1
        case "getDate", "getUTCDate": n = components.day ?? 1
        case "getDay", "getUTCDay": n = (components.weekday ?? 1) - 1
        case "getFullYear": n = components.year ?? 1
        case "getHours", "getUTCHours": n = components.hour ?? 0
        case "getMinutes", "getUTCMinutes": n = components.minute ?? 0
        case "getSeconds", "getUTCSeconds": n = components.second ?? 0
        case "getMilliseconds": n = (components.nanosecond ?? 0) / 1_000_000
        default: throw SceneDrawingError.unsupported("controller date field")
        }
        return .number(Double(n))
    }

    func math(_ key: String, _ args: [Value]) throws -> Value {
        let x = args.first?.scalar ?? .nan
        switch key {
        case "floor": return .number(floor(x))
        case "ceil": return .number(ceil(x))
        case "round": return .number(floor(x + 0.5))
        case "abs": return .number(abs(x))
        case "min": return .number(args.map(\.scalar).min() ?? .nan)
        case "max": return .number(args.map(\.scalar).max() ?? .nan)
        case "sin": return .number(sin(x))
        case "cos": return .number(cos(x))
        case "acos": return .number(acos(x))
        case "sqrt": return .number(sqrt(x))
        case "pow" where args.count == 2: return .number(pow(x, args[1].scalar))
        case "random":
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return .number(Double(seed >> 11) / 9007199254740992)
        default: throw SceneDrawingError.unsupported("controller arithmetic")
        }
    }
}
