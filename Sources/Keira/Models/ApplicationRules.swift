import Foundation

/// The observable application state that makes a rule eligible.
///
/// Specificity is intentionally ordered from the broadest condition to the
/// narrowest one. The evaluator uses that ordering only after explicit rule
/// priority has been considered.
public enum ApplicationRuleCondition: String, Codable, CaseIterable, Sendable {
    case isRunning
    case isFocused
    case isFullscreen

    var specificity: Int {
        switch self {
        case .isRunning: 1
        case .isFocused: 2
        case .isFullscreen: 3
        }
    }
}

/// A renderer-independent action selected by an application rule.
public enum ApplicationRuleAction: String, Codable, CaseIterable, Sendable {
    case keepRunning
    case mute
    case pause
    case stopAndRelease

    /// Equal-priority, equally-specific conflicts favor releasing more
    /// resources. This gives malformed or overlapping rule sets a predictable,
    /// battery-conscious result.
    var safetyRank: Int {
        switch self {
        case .keepRunning: 1
        case .mute: 2
        case .pause: 3
        case .stopAndRelease: 4
        }
    }
}

/// Optional content loaded when this rule becomes the deterministic winner.
/// Playback behavior remains independent, so a rule can both load content and
/// pause/mute/release it according to the user's intent.
public enum ApplicationRuleContentAction: Codable, Equatable, Sendable {
    case wallpaper(projectID: String)
    case playlist(playlistID: UUID)
    case displayProfile(profileID: UUID)
}

/// A stable rule keyed by a macOS bundle identifier rather than a process path.
public struct ApplicationRule: Identifiable, Codable, Equatable, Sendable {
    public static let supportedPriorityRange = -1_000 ... 1_000

    public var id: UUID
    public var bundleIdentifier: String
    public var condition: ApplicationRuleCondition
    public var action: ApplicationRuleAction
    public var contentAction: ApplicationRuleContentAction?
    public var priority: Int
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        bundleIdentifier: String,
        condition: ApplicationRuleCondition,
        action: ApplicationRuleAction,
        contentAction: ApplicationRuleContentAction? = nil,
        priority: Int = 0,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.condition = condition
        self.action = action
        self.contentAction = contentAction
        self.priority = priority
        self.isEnabled = isEnabled
    }
}

/// The persisted, renderer-independent application-rule library.
public struct ApplicationRuleSet: Equatable, Sendable {
    public var rules: [ApplicationRule]

    public init(rules: [ApplicationRule] = []) {
        self.rules = rules
    }

    public static let empty = ApplicationRuleSet()
}

/// Public-API application state supplied to the pure rule evaluator.
///
/// Focused and fullscreen applications are necessarily running, so the
/// initializer repairs an inconsistent observation by setting `isRunning`.
public struct ApplicationActivity: Equatable, Sendable {
    public var bundleIdentifier: String
    public var isRunning: Bool
    public var isFocused: Bool
    public var isFullscreen: Bool

    public init(
        bundleIdentifier: String,
        isRunning: Bool,
        isFocused: Bool = false,
        isFullscreen: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.isRunning = isRunning || isFocused || isFullscreen
        self.isFocused = isFocused
        self.isFullscreen = isFullscreen
    }
}

/// A point-in-time application snapshot, canonicalized and keyed by bundle ID.
/// Duplicate process observations for the same bundle are merged with OR
/// semantics, which supports apps that own more than one running process.
public struct ApplicationRuleState: Equatable, Sendable {
    private var activitiesByBundleIdentifier: [String: ApplicationActivity]

    public init(applications: [ApplicationActivity] = []) {
        var activities: [String: ApplicationActivity] = [:]

        for application in applications {
            guard let key = ApplicationBundleIdentifierKey.normalized(
                application.bundleIdentifier
            ) else {
                continue
            }

            if let existing = activities[key] {
                activities[key] = ApplicationActivity(
                    bundleIdentifier: key,
                    isRunning: existing.isRunning || application.isRunning,
                    isFocused: existing.isFocused || application.isFocused,
                    isFullscreen: existing.isFullscreen || application.isFullscreen
                )
            } else {
                activities[key] = ApplicationActivity(
                    bundleIdentifier: key,
                    isRunning: application.isRunning,
                    isFocused: application.isFocused,
                    isFullscreen: application.isFullscreen
                )
            }
        }

        activitiesByBundleIdentifier = activities
    }

    public var applications: [ApplicationActivity] {
        activitiesByBundleIdentifier.values.sorted {
            $0.bundleIdentifier < $1.bundleIdentifier
        }
    }

    public func activity(forBundleIdentifier bundleIdentifier: String) -> ApplicationActivity? {
        guard let key = ApplicationBundleIdentifierKey.normalized(bundleIdentifier) else {
            return nil
        }
        return activitiesByBundleIdentifier[key]
    }
}

/// The winning rule together with enough evidence for status UI and logging.
public struct ApplicationRuleDecision: Equatable, Sendable {
    public let action: ApplicationRuleAction
    public let matchedRuleID: UUID
    public let bundleIdentifier: String
    public let condition: ApplicationRuleCondition
    public let priority: Int
    public let contentAction: ApplicationRuleContentAction?

    public init(
        action: ApplicationRuleAction,
        matchedRuleID: UUID,
        bundleIdentifier: String,
        condition: ApplicationRuleCondition,
        priority: Int,
        contentAction: ApplicationRuleContentAction? = nil
    ) {
        self.action = action
        self.matchedRuleID = matchedRuleID
        self.bundleIdentifier = bundleIdentifier
        self.condition = condition
        self.priority = priority
        self.contentAction = contentAction
    }
}

/// Pure application-rule evaluation with deterministic conflict resolution.
public struct ApplicationRuleEvaluator: Sendable {
    public static func evaluate(
        rules: ApplicationRuleSet,
        state: ApplicationRuleState
    ) -> ApplicationRuleDecision? {
        let candidates = rules.rules.compactMap { rule -> Candidate? in
            guard
                rule.isEnabled,
                let bundleKey = ApplicationBundleIdentifierKey.normalized(rule.bundleIdentifier),
                let activity = state.activity(forBundleIdentifier: bundleKey),
                matches(rule.condition, activity: activity)
            else {
                return nil
            }

            return Candidate(rule: rule, bundleIdentifier: bundleKey)
        }

        guard let winner = candidates.sorted(by: ranksBefore).first else {
            return nil
        }

        return ApplicationRuleDecision(
            action: winner.rule.action,
            matchedRuleID: winner.rule.id,
            bundleIdentifier: winner.bundleIdentifier,
            condition: winner.rule.condition,
            priority: winner.rule.priority,
            contentAction: winner.rule.contentAction
        )
    }

    private struct Candidate {
        let rule: ApplicationRule
        let bundleIdentifier: String
    }

    private static func matches(
        _ condition: ApplicationRuleCondition,
        activity: ApplicationActivity
    ) -> Bool {
        switch condition {
        case .isRunning:
            activity.isRunning
        case .isFocused:
            activity.isFocused
        case .isFullscreen:
            activity.isFullscreen
        }
    }

    /// Strict total ordering, independent of persisted array order:
    /// explicit priority, condition specificity, resource safety, bundle ID,
    /// and finally the stable rule ID.
    private static func ranksBefore(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        if lhs.rule.priority != rhs.rule.priority {
            return lhs.rule.priority > rhs.rule.priority
        }
        if lhs.rule.condition.specificity != rhs.rule.condition.specificity {
            return lhs.rule.condition.specificity > rhs.rule.condition.specificity
        }
        if lhs.rule.action.safetyRank != rhs.rule.action.safetyRank {
            return lhs.rule.action.safetyRank > rhs.rule.action.safetyRank
        }
        if lhs.bundleIdentifier != rhs.bundleIdentifier {
            return lhs.bundleIdentifier < rhs.bundleIdentifier
        }
        return lhs.rule.id.uuidString < rhs.rule.id.uuidString
    }
}

enum ApplicationBundleIdentifierKey {
    static func normalized(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.lowercased()
    }

    static func isValidForPersistence(_ value: String) -> Bool {
        guard
            value == value.trimmingCharacters(in: .whitespacesAndNewlines),
            normalized(value) != nil
        else {
            return false
        }

        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        return value.rangeOfCharacter(from: forbidden) == nil
    }
}
