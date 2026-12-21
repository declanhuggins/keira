import Foundation

/// Build metadata for an independent protocol-v1 provider. The original schema
/// records external provenance. The in-tree provider has no external toolchain.
/// Validate each schema independently. Metadata does not authenticate code.
struct SceneRendererComponentManifest: Codable, Equatable, Sendable {
    static let resourceName = "KeiraSceneRenderer.json"
    static let componentIdentifier = "com.keiraengine.keira.scene-renderer"

    let schemaVersion: Int
    let componentIdentifier: String
    let componentVersion: String
    let protocolVersion: Int
    let providerRepository: String?
    let providerCommit: String?
    let glslangRepository: String?
    let glslangCommit: String?
    let spirvCrossRepository: String?
    let spirvCrossCommit: String?
    let patches: [String]?
    let implementation: String?
    let license: String?

    var isNativeCandidate: Bool { schemaVersion == 2 && implementation == "KeiraRenderer" }

    var isSupported: Bool {
        guard componentIdentifier == Self.componentIdentifier,
              protocolVersion == SceneRuntimeLocator.supportedProtocolVersion,
              isShortDisplayValue(componentVersion, maximumLength: 64) else { return false }
        if isNativeCandidate {
            return license == "MIT" && providerRepository == nil && providerCommit == nil
                && glslangRepository == nil && glslangCommit == nil && spirvCrossRepository == nil
                && spirvCrossCommit == nil && patches == nil
        }
        guard schemaVersion == 1, implementation == nil, license == nil,
              let providerRepository, let glslangRepository, let spirvCrossRepository,
              let providerCommit, let glslangCommit, let spirvCrossCommit, let patches else { return false }
        return isHTTPSRepository(providerRepository)
            && isHTTPSRepository(glslangRepository)
            && isHTTPSRepository(spirvCrossRepository)
            && isFullGitCommit(providerCommit)
            && isFullGitCommit(glslangCommit)
            && isFullGitCommit(spirvCrossCommit)
            && !patches.isEmpty
            && patches.count <= 64
            && Set(patches).count == patches.count
            && patches.allSatisfy(isSafePatchName)
    }

    var abbreviatedProviderCommit: String { String((providerCommit ?? "").prefix(8)) }
    var abbreviatedGlslangCommit: String { String((glslangCommit ?? "").prefix(8)) }
    var abbreviatedSpirvCrossCommit: String { String((spirvCrossCommit ?? "").prefix(8)) }

    private func isHTTPSRepository(_ value: String) -> Bool {
        guard value.utf8.count <= 512,
              let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              components.host != nil,
              components.user == nil,
              components.password == nil else {
            return false
        }
        return true
    }

    private func isFullGitCommit(_ value: String) -> Bool {
        value.utf8.count == 40 && value.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 48 ... 57, 65 ... 70, 97 ... 102:
                true
            default:
                false
            }
        }
    }

    private func isShortDisplayValue(_ value: String, maximumLength: Int) -> Bool {
        !value.isEmpty
            && value.utf8.count <= maximumLength
            && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    private func isSafePatchName(_ value: String) -> Bool {
        isShortDisplayValue(value, maximumLength: 128)
            && value.hasSuffix(".patch")
            && !value.contains("/")
            && !value.contains("\\")
            && value != "."
            && value != ".."
    }
}
