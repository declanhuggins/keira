import Foundation
import ObjectiveC.runtime

/// The private snapshot wrapper is created without a public initializer, so its
/// Objective-C layout is part of Keira's runtime compatibility boundary. Keep
/// the inspection pure and value-based so unsupported OS layouts fail closed
/// before any raw pointer write occurs.
struct WallpaperSnapshotRuntimeContract: Sendable {
    let instanceSize: Int
    let rawValueOffset: Int?
    let hasEncodeWithCoder: Bool
    let supportsSecureCoding: Bool

    var problems: [String] {
        var result: [String] = []
        guard let rawValueOffset else {
            return ["missing rawValue ivar"]
        }
        if rawValueOffset < 0
            || rawValueOffset + MemoryLayout<UnsafeRawPointer>.size > instanceSize {
            result.append("rawValue ivar is outside the instance layout")
        }
        if !hasEncodeWithCoder {
            result.append("missing encodeWithCoder:")
        }
        if !supportsSecureCoding {
            result.append("NSSecureCoding is unavailable")
        }
        return result
    }

    var isUsable: Bool { problems.isEmpty }
}

enum WallpaperRuntimeCompatibility {
    static func snapshotContract(for snapshotClass: AnyClass) -> WallpaperSnapshotRuntimeContract {
        let rawValueOffset = class_getInstanceVariable(snapshotClass, "rawValue")
            .map { ivar_getOffset($0) }
        return WallpaperSnapshotRuntimeContract(
            instanceSize: class_getInstanceSize(snapshotClass),
            rawValueOffset: rawValueOffset,
            hasEncodeWithCoder: class_getInstanceMethod(
                snapshotClass,
                NSSelectorFromString("encodeWithCoder:")
            ) != nil,
            supportsSecureCoding: (snapshotClass as? NSSecureCoding.Type)?.supportsSecureCoding == true
        )
    }
}
