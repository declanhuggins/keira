import SwiftUI

struct EditorSceneTextStyle: Sendable, Equatable {
    enum Horizontal: String { case left, center, right }
    enum Vertical: String { case top, center, bottom }
    enum Anchor: String, CaseIterable {
        case topleft, top, topright, left, center, right, bottomleft, bottom, bottomright
    }

    var horizontal: Horizontal?
    var vertical: Vertical?
    var anchor: Anchor?
    var tint: SIMD3<Double>
    let font: String?

    init(object: [String: Any]) {
        func string(_ key: String) -> String? {
            (object[key] as? String)?.lowercased().replacingOccurrences(of: " ", with: "")
        }
        horizontal = string("horizontalalign").flatMap(Horizontal.init)
        vertical = string("verticalalign").flatMap(Vertical.init)
        anchor = string("alignment").flatMap(Anchor.init)
        font = (object["font"] as? String)?.split(separator: "/").last.map { String($0.prefix(120)) }
        let value = (object["color"] as? [String: Any])?["value"] ?? object["color"]
        let parts = (value as? [Double]) ?? (value as? String)?.split(whereSeparator: \.isWhitespace)
            .compactMap { Double($0) } ?? []
        if parts.count >= 3, parts.prefix(3).allSatisfy(\.isFinite) {
            tint = SIMD3(parts[0], parts[1], parts[2])
        } else {
            tint = SIMD3(repeating: 1)
        }
    }

    func apply(to object: inout [String: Any]) throws {
        let old = Self(object: object)
        if old.horizontal != horizontal { object["horizontalalign"] = horizontal?.rawValue }
        if old.vertical != vertical { object["verticalalign"] = vertical?.rawValue }
        if old.anchor != anchor { object["alignment"] = anchor?.rawValue }
        guard tint != old.tint else { return }
        let values = [tint.x, tint.y, tint.z]
        guard values.allSatisfy({ (0...1).contains($0) }) else {
            throw EditorFailure("Choose a valid text color.")
        }
        var binding = object["color"] as? [String: Any]
        let raw = binding?["value"] ?? object["color"]
        let result: Any
        if let array = raw as? [Any] {
            result = values.map { $0 as Any } + array.dropFirst(3)
        } else {
            let suffix = (raw as? String)?.split(whereSeparator: \.isWhitespace).dropFirst(3).map(String.init) ?? []
            result = (values.map { String($0) } + suffix).joined(separator: " ")
        }
        if binding != nil {
            binding?["value"] = result
            object["color"] = binding
        } else { object["color"] = result }
    }
}

struct EditorSceneTextInspector: View {
    @Binding var style: EditorSceneTextStyle

    var body: some View {
        Section("Text Style") {
            if let font = style.font { LabeledContent("Font", value: font).lineLimit(1) }
            ColorPicker("Text Color", selection: Binding(get: {
                let tint = style.tint
                return Color(.sRGB, red: tint.x, green: tint.y, blue: tint.z)
            }, set: { color in
                guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                style.tint = SIMD3(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
                    .clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 1))
            }), supportsOpacity: false)
            Picker("Horizontal", selection: $style.horizontal) {
                Text("Automatic").tag(EditorSceneTextStyle.Horizontal?.none)
                Text("Left").tag(EditorSceneTextStyle.Horizontal.left)
                Text("Center").tag(EditorSceneTextStyle.Horizontal.center)
                Text("Right").tag(EditorSceneTextStyle.Horizontal.right)
            }
            Picker("Vertical", selection: $style.vertical) {
                Text("Automatic").tag(EditorSceneTextStyle.Vertical?.none)
                Text("Top").tag(EditorSceneTextStyle.Vertical.top)
                Text("Center").tag(EditorSceneTextStyle.Vertical.center)
                Text("Bottom").tag(EditorSceneTextStyle.Vertical.bottom)
            }
            Picker("Anchor", selection: $style.anchor) {
                Text("Automatic").tag(EditorSceneTextStyle.Anchor?.none)
                ForEach(EditorSceneTextStyle.Anchor.allCases, id: \.self) { anchor in
                    Text(anchor.rawValue.replacingOccurrences(of: "top", with: "top ")
                        .replacingOccurrences(of: "bottom", with: "bottom ").capitalized).tag(anchor)
                }
            }
        }
    }
}
