import Foundation
import XCTest
@testable import Keira

final class ApplicationRulesPersistenceTests: XCTestCase {
    func testMissingFileLoadsAsEmptyRuleSet() throws {
        try withTemporaryDirectory { directory in
            let persistence = ApplicationRulesPersistence(
                fileURL: directory.appendingPathComponent("nested/application-rules.json")
            )

            XCTAssertEqual(try persistence.load(), .empty)
        }
    }

    func testLoadsLegacyFallbackWhenCanonicalFileIsMissing() throws {
        try withTemporaryDirectory { directory in
            let canonicalURL = directory.appendingPathComponent("current/Keira/application-rules.json")
            let legacyURL = directory.appendingPathComponent("KEIRA/application-rules.json")
            let ruleSet = ApplicationRuleSet(rules: [makeRule(id: uuid(9), action: .pause)])
            try ApplicationRulesPersistence(fileURL: legacyURL).save(ruleSet)

            let persistence = ApplicationRulesPersistence(
                fileURL: canonicalURL,
                fallbackFileURL: legacyURL
            )
            XCTAssertEqual(try persistence.load(), ruleSet)
        }
    }

    func testSaveAndLoadRoundTripAllConditionsAndActions() throws {
        try withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("config/application-rules.json")
            let persistence = ApplicationRulesPersistence(fileURL: fileURL)
            let ruleSet = ApplicationRuleSet(rules: [
                makeRule(
                    id: uuid(1),
                    bundleIdentifier: "com.apple.Safari",
                    condition: .isRunning,
                    action: .keepRunning,
                    priority: -5
                ),
                makeRule(
                    id: uuid(2),
                    bundleIdentifier: "com.example.Editor",
                    condition: .isFocused,
                    action: .pause,
                    priority: 10,
                    isEnabled: false
                ),
                makeRule(
                    id: uuid(3),
                    bundleIdentifier: "com.example.Game",
                    condition: .isFullscreen,
                    action: .stopAndRelease,
                    priority: 25
                ),
            ])

            try persistence.save(ruleSet)

            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
            XCTAssertEqual(try persistence.load(), ruleSet)

            let json = try String(contentsOf: fileURL, encoding: .utf8)
            XCTAssertTrue(json.contains("\"schemaVersion\" : 1"))
            XCTAssertTrue(json.contains("\"stopAndRelease\""))
        }
    }

    func testSavingOverCurrentSchemaAtomicallyReplacesTheRuleSet() throws {
        try withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("application-rules.json")
            let persistence = ApplicationRulesPersistence(fileURL: fileURL)
            let original = ApplicationRuleSet(rules: [
                makeRule(id: uuid(1), action: .pause),
            ])
            let replacement = ApplicationRuleSet(rules: [
                makeRule(id: uuid(2), action: .stopAndRelease),
            ])

            try persistence.save(original)
            try persistence.save(replacement)

            XCTAssertEqual(try persistence.load(), replacement)
        }
    }

    func testFutureSchemaIsDetectedBeforeItsIncompatibleBodyIsDecoded() throws {
        try withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("application-rules.json")
            let original = Data(
                """
                {
                  "schemaVersion": 99,
                  "rules": "a future schema can use a completely different representation"
                }
                """.utf8
            )
            try original.write(to: fileURL)
            let persistence = ApplicationRulesPersistence(fileURL: fileURL)

            XCTAssertThrowsError(try persistence.load()) { error in
                XCTAssertEqual(
                    error as? ApplicationRulesPersistenceError,
                    .unsupportedSchemaVersion(99)
                )
            }
            XCTAssertEqual(try Data(contentsOf: fileURL), original)
        }
    }

    func testSaveRefusesToOverwriteUnknownSchema() throws {
        try withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("application-rules.json")
            let original = Data(
                """
                {
                  "schemaVersion": 2,
                  "rules": []
                }
                """.utf8
            )
            try original.write(to: fileURL)
            let persistence = ApplicationRulesPersistence(fileURL: fileURL)

            XCTAssertThrowsError(
                try persistence.save(
                    ApplicationRuleSet(rules: [makeRule(id: uuid(1), action: .pause)])
                )
            ) { error in
                XCTAssertEqual(
                    error as? ApplicationRulesPersistenceError,
                    .refusingToOverwriteUnsupportedSchemaVersion(2)
                )
            }
            XCTAssertEqual(try Data(contentsOf: fileURL), original)
        }
    }

    func testUnknownValueInCurrentSchemaFailsWithoutMutatingTheFile() throws {
        try withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("application-rules.json")
            let original = Data(
                """
                {
                  "schemaVersion": 1,
                  "rules": [{
                    "id": "10000000-0000-0000-0000-000000000001",
                    "bundleIdentifier": "com.example.Game",
                    "condition": "isFullscreen",
                    "action": "hibernate",
                    "priority": 0,
                    "isEnabled": true
                  }]
                }
                """.utf8
            )
            try original.write(to: fileURL)
            let persistence = ApplicationRulesPersistence(fileURL: fileURL)

            XCTAssertThrowsError(try persistence.load()) { error in
                XCTAssertTrue(error is DecodingError)
            }
            XCTAssertEqual(try Data(contentsOf: fileURL), original)
        }
    }

    func testDuplicateRuleIDsAreRejectedBeforeWriting() throws {
        try withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("application-rules.json")
            let persistence = ApplicationRulesPersistence(fileURL: fileURL)
            let id = uuid(1)

            XCTAssertThrowsError(
                try persistence.save(
                    ApplicationRuleSet(rules: [
                        makeRule(id: id, action: .pause),
                        makeRule(id: id, action: .stopAndRelease),
                    ])
                )
            ) { error in
                guard case .invalidRuleSet(let reason) = error as? ApplicationRulesPersistenceError else {
                    return XCTFail("Expected invalidRuleSet, got \(error)")
                }
                XCTAssertTrue(reason.contains("appears more than once"))
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        }
    }

    func testInvalidBundleIdentifiersAreRejectedBeforeWriting() throws {
        try withTemporaryDirectory { directory in
            let persistence = ApplicationRulesPersistence(
                fileURL: directory.appendingPathComponent("application-rules.json")
            )
            let invalidIdentifiers = ["", " com.example.Game", "com.example.Game ", "com.example. Game"]

            for (index, bundleIdentifier) in invalidIdentifiers.enumerated() {
                XCTAssertThrowsError(
                    try persistence.save(
                        ApplicationRuleSet(rules: [
                            makeRule(
                                id: uuid(index + 1),
                                bundleIdentifier: bundleIdentifier,
                                action: .pause
                            ),
                        ])
                    )
                ) { error in
                    guard case .invalidRuleSet = error as? ApplicationRulesPersistenceError else {
                        return XCTFail("Expected invalidRuleSet, got \(error)")
                    }
                }
            }
        }
    }

    func testOutOfRangePriorityIsRejectedBeforeWriting() throws {
        try withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("application-rules.json")
            let persistence = ApplicationRulesPersistence(fileURL: fileURL)
            let invalidPriority = ApplicationRule.supportedPriorityRange.upperBound + 1

            XCTAssertThrowsError(
                try persistence.save(
                    ApplicationRuleSet(rules: [
                        makeRule(id: uuid(1), action: .pause, priority: invalidPriority),
                    ])
                )
            ) { error in
                guard case .invalidRuleSet(let reason) = error as? ApplicationRulesPersistenceError else {
                    return XCTFail("Expected invalidRuleSet, got \(error)")
                }
                XCTAssertTrue(reason.contains("priority"))
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        }
    }

    private func makeRule(
        id: UUID,
        bundleIdentifier: String = "com.example.Game",
        condition: ApplicationRuleCondition = .isRunning,
        action: ApplicationRuleAction,
        priority: Int = 0,
        isEnabled: Bool = true
    ) -> ApplicationRule {
        ApplicationRule(
            id: id,
            bundleIdentifier: bundleIdentifier,
            condition: condition,
            action: action,
            priority: priority,
            isEnabled: isEnabled
        )
    }

    private func uuid(_ suffix: Int) -> UUID {
        UUID(
            uuidString: String(
                format: "10000000-0000-0000-0000-%012d",
                suffix
            )
        )!
    }
}
