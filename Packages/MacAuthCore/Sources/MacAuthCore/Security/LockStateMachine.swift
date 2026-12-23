import Foundation

/// When Privacy Lock engages automatically.
public enum AutoLockTiming: String, Sendable, Codable, CaseIterable, Hashable {
    case whenInactive
    case after1Minute
    case after5Minutes
    case after15Minutes
    case manualOnly

    public var idleInterval: TimeInterval? {
        switch self {
        case .after1Minute: 60
        case .after5Minutes: 300
        case .after15Minutes: 900
        case .whenInactive, .manualOnly: nil
        }
    }

    public var displayName: String {
        switch self {
        case .whenInactive: "When MacAuth isn’t the active app"
        case .after1Minute: "After 1 minute of inactivity"
        case .after5Minutes: "After 5 minutes of inactivity"
        case .after15Minutes: "After 15 minutes of inactivity"
        case .manualOnly: "Only when I lock it"
        }
    }
}

public struct LockPolicy: Sendable, Codable, Hashable {
    public var isEnabled: Bool
    public var timing: AutoLockTiming
    public var lockOnSleep: Bool

    /// Privacy Lock is off until the user enables it; when enabled, the
    /// default is five minutes of inactivity.
    public init(isEnabled: Bool = false, timing: AutoLockTiming = .after5Minutes, lockOnSleep: Bool = true) {
        self.isEnabled = isEnabled
        self.timing = timing
        self.lockOnSleep = lockOnSleep
    }
}

public enum LockEvent: Sendable, Equatable {
    case userActivity(Date)
    case appResignedActive(Date)
    case appBecameActive(Date)
    case systemWillSleep
    case screenLocked
    case tick(Date)
    case manualLock
    case unlocked(Date)
}

/// Pure lock policy logic, separated from LocalAuthentication and AppKit so it
/// can be tested deterministically.
public struct LockStateMachine: Sendable, Equatable {
    public private(set) var isLocked: Bool
    public var policy: LockPolicy {
        didSet { if !policy.isEnabled { isLocked = false } }
    }
    private var lastActivity: Date
    private var isAppActive = true

    /// If the lock is enabled, MacAuth starts locked.
    public init(policy: LockPolicy, now: Date) {
        self.policy = policy
        self.isLocked = policy.isEnabled
        self.lastActivity = now
    }

    /// Applies an event; returns `true` if it caused a transition to locked.
    @discardableResult
    public mutating func handle(_ event: LockEvent) -> Bool {
        let wasLocked = isLocked
        switch event {
        case let .userActivity(date):
            if !isLocked, isAppActive { lastActivity = date }
        case let .appResignedActive(date):
            isAppActive = false
            if policy.isEnabled, policy.timing == .whenInactive { isLocked = true }
            if !isLocked { lastActivity = max(lastActivity, date) }
        case let .appBecameActive(date):
            isAppActive = true
            evaluateIdle(at: date)
            if !isLocked { lastActivity = date }
        case .systemWillSleep, .screenLocked:
            if policy.isEnabled, policy.lockOnSleep { isLocked = true }
        case let .tick(date):
            evaluateIdle(at: date)
        case .manualLock:
            // Manual locking is always available: unlocking uses the Mac's
            // own owner authentication, which every account has.
            isLocked = true
        case let .unlocked(date):
            isLocked = false
            lastActivity = date
        }
        return !wasLocked && isLocked
    }

    private mutating func evaluateIdle(at date: Date) {
        guard policy.isEnabled, !isLocked, let interval = policy.timing.idleInterval else { return }
        if date.timeIntervalSince(lastActivity) >= interval { isLocked = true }
    }
}
