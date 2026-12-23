import AppKit
import Foundation
import MacAuthCore
import Observation

/// Owns Privacy Lock state. Policy decisions live in the tested
/// `LockStateMachine`; this class feeds it system events and performs
/// LocalAuthentication.
@MainActor
@Observable
final class LockController {
    private(set) var isLocked: Bool
    private(set) var isAuthenticating = false
    private(set) var lastFailure: String?
    private(set) var capability: AuthCapability

    @ObservationIgnored private var machine: LockStateMachine
    @ObservationIgnored private let authenticator: any DeviceAuthenticating
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var eventMonitor: Any?
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var lastActivityNote = Date.distantPast
    /// Called whenever MacAuth transitions to locked.
    @ObservationIgnored var onLock: (() -> Void)?
    @ObservationIgnored var onUnlock: (() -> Void)?
    @ObservationIgnored var diagnostics: DiagnosticsCenter?

    init(policy: LockPolicy, authenticator: any DeviceAuthenticating) {
        self.authenticator = authenticator
        self.machine = LockStateMachine(policy: policy, now: Date())
        self.isLocked = machine.isLocked
        self.capability = authenticator.capability()
    }

    var policy: LockPolicy { machine.policy }

    func refreshCapability() {
        capability = authenticator.capability()
    }

    func updatePolicy(_ policy: LockPolicy) {
        machine.policy = policy
        syncState()
        updateIdleTimer()
    }

    func lockNow() {
        handle(.manualLock)
    }

    func handle(_ event: LockEvent) {
        machine.handle(event)
        syncState()
    }

    /// Unlocks after device-owner authentication.
    func unlock() async {
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        lastFailure = nil
        defer { isAuthenticating = false }
        switch await authenticator.authenticate(reason: "unlock your verification codes") {
        case .success:
            handle(.unlocked(Date()))
        case .cancelled:
            break
        case .failed:
            lastFailure = "MacAuth couldn’t verify it’s you. Your accounts are still protected."
            diagnostics?.record(.authenticationFailed)
        case let .unavailable(reason):
            lastFailure = reason
            diagnostics?.record(.authenticationFailed)
        }
    }

    /// Fresh authentication for reveal, secret copy, backup export, and bulk
    /// deletion. Never cached: every sensitive action asks again.
    func authorizeSensitiveAction(_ reason: String) async -> Bool {
        guard !isLocked else { return false }
        let outcome = await authenticator.authenticate(reason: reason)
        if outcome == .failed { diagnostics?.record(.authenticationFailed) }
        return outcome == .success
    }

    private func syncState() {
        let wasLocked = isLocked
        isLocked = machine.isLocked
        if isLocked, !wasLocked {
            Log.lock.info("Locked")
            onLock?()
        } else if !isLocked, wasLocked {
            onUnlock?()
        }
        updateIdleTimer()
    }

    // MARK: System events

    func startMonitoring() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handle(.appResignedActive(Date())) }
        })
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handle(.appBecameActive(Date())) }
        })

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handle(.systemWillSleep) }
            })
        }
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handle(.screenLocked) }
        })

        // Local (in-app) activity only; MacAuth never monitors other apps.
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated { self?.noteActivity() }
            return event
        }
        updateIdleTimer()
    }

    private func noteActivity() {
        let date = Date()
        // Throttle: the state machine only needs coarse activity timestamps.
        guard date.timeIntervalSince(lastActivityNote) > 2 else { return }
        lastActivityNote = date
        machine.handle(.userActivity(date))
    }

    private func updateIdleTimer() {
        let needsTimer = machine.policy.isEnabled && !machine.isLocked && machine.policy.timing.idleInterval != nil
        if needsTimer {
            guard idleTask == nil else { return }
            idleTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    guard let self, !Task.isCancelled else { return }
                    self.handle(.tick(Date()))
                }
            }
        } else {
            idleTask?.cancel()
            idleTask = nil
        }
    }
}
