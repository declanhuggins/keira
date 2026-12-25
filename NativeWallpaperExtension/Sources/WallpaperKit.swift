// SPDX-License-Identifier: MIT
import Foundation
import IOSurface
import ObjectiveC

/// Use WallpaperExtensionKit's own method signatures, argument class sets
/// and secure coders. Reject connections if the basic protocol is missing.
enum WallpaperKit {
    static let available: Bool = {
        let binary = "/System/Library/PrivateFrameworks/WallpaperExtensionKit.framework/WallpaperExtensionKit"
        return dlopen(binary, RTLD_NOW | RTLD_LOCAL) != nil
    }()

    static func interface(proxy: Bool = false) -> NSXPCInterface? {
        let name = proxy ? "WallpaperExtensionProxyXPCProtocol" : "WallpaperExtensionXPCProtocol"
        guard available, let api = NSProtocolFromString("WallpaperExtensionKit." + name) else { return nil }
        return NSXPCInterface(with: api)
    }

    static func object<T: Encodable>(_ value: T, key: String, type: String) -> AnyObject? {
        guard available, let model = NSClassFromString(type) as? any NSSecureCoding.Type,
              model.supportsSecureCoding else { return nil }
        do {
            let encoder = NSKeyedArchiver(requiringSecureCoding: true)
            try encoder.encodeEncodable(value, forKey: key)
            encoder.finishEncoding()
            let decoder = try NSKeyedUnarchiver(forReadingFrom: encoder.encodedData)
            defer { decoder.finishDecoding() }
            return model.init(coder: decoder)
        } catch { return nil }
    }

    static func settings(_ catalog: SettingsCatalog) -> AnyObject? {
        object(catalog, key: "WallpaperSettingsViewModels", type: "WallpaperSettingsViewModelsXPC")
    }

    static func context(_ number: UInt32) -> AnyObject? {
        guard number > 0 else { return nil }
        return object(number, key: "UInt32", type: "WallpaperRemoteContextXPC")
    }

    static func snapshot(_ surface: IOSurface) -> AnyObject? {
        // The snapshot carries an IOSurface right through the XPC encoder.
        // A keyed data archive cannot transport that right. Support only the
        // observed one-reference wrapper and leave encoding to the native class.
        guard available, let type = NSClassFromString("WallpaperSnapshotXPC") else { return nil }
        let contract = WallpaperRuntimeCompatibility.snapshotContract(for: type)
        guard contract.isUsable, let offset = contract.rawValueOffset,
              offset == MemoryLayout<UnsafeRawPointer>.stride,
              contract.instanceSize == 2 * offset,
              let box = class_createInstance(type, 0) as AnyObject? else { return nil }
        let field = Unmanaged.passUnretained(box).toOpaque().advanced(by: offset)
        field.initializeMemory(as: IOSurface.self, repeating: surface, count: 1)
        return box
    }

    static func identifier(_ value: Any?) -> UUID? {
        guard let value else { return nil }
        return Mirror(reflecting: value).descendant("box", "rawValue", "id") as? UUID
    }
}
