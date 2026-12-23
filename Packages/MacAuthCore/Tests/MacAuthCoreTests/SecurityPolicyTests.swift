import Foundation
import Testing
@testable import MacAuthCore

@Suite("Privacy Lock policy")
struct LockStateMachineTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test("Disabled lock never engages automatically; manual lock always works")
    func disabled() {
        var machine = LockStateMachine(policy: LockPolicy(), now: t0)
        #expect(!machine.isLocked)
        machine.handle(.appResignedActive(t0))
        machine.handle(.systemWillSleep)
        machine.handle(.tick(t0.addingTimeInterval(10_000)))
        #expect(!machine.isLocked)
        let didLock = machine.handle(.manualLock)
        #expect(didLock)
        #expect(machine.isLocked)
    }

    @Test("Enabled lock starts locked and defaults to five minutes")
    func startsLocked() {
        let policy = LockPolicy(isEnabled: true)
        #expect(policy.timing == .after5Minutes)
        let machine = LockStateMachine(policy: policy, now: t0)
        #expect(machine.isLocked)
    }

    @Test("Idle timeout counts from last activity")
    func idle() {
        var machine = LockStateMachine(policy: LockPolicy(isEnabled: true, timing: .after1Minute), now: t0)
        machine.handle(.unlocked(t0))
        machine.handle(.userActivity(t0.addingTimeInterval(50)))
        machine.handle(.tick(t0.addingTimeInterval(100)))
        #expect(!machine.isLocked)
        let didLock = machine.handle(.tick(t0.addingTimeInterval(111)))
        #expect(didLock)
    }

    @Test("Background time counts toward the idle timeout")
    func background() {
        var machine = LockStateMachine(policy: LockPolicy(isEnabled: true, timing: .after5Minutes), now: t0)
        machine.handle(.unlocked(t0))
        machine.handle(.appResignedActive(t0.addingTimeInterval(10)))
        // Activity while inactive (e.g. hover) doesn't reset the timer.
        machine.handle(.userActivity(t0.addingTimeInterval(200)))
        machine.handle(.appBecameActive(t0.addingTimeInterval(400)))
        #expect(machine.isLocked)
    }

    @Test("When-inactive locks on resign; sleep locks when enabled")
    func inactiveAndSleep() {
        var machine = LockStateMachine(policy: LockPolicy(isEnabled: true, timing: .whenInactive), now: t0)
        machine.handle(.unlocked(t0))
        let didLock = machine.handle(.appResignedActive(t0))
        #expect(didLock)
        machine.handle(.unlocked(t0))
        let didLockOnScreenLock = machine.handle(.screenLocked)
        #expect(didLockOnScreenLock)

        var noSleep = LockStateMachine(policy: LockPolicy(isEnabled: true, timing: .manualOnly, lockOnSleep: false), now: t0)
        noSleep.handle(.unlocked(t0))
        noSleep.handle(.systemWillSleep)
        noSleep.handle(.tick(t0.addingTimeInterval(100_000)))
        #expect(!noSleep.isLocked)
    }

    @Test("Turning the lock off unlocks")
    func disableUnlocks() {
        var machine = LockStateMachine(policy: LockPolicy(isEnabled: true), now: t0)
        #expect(machine.isLocked)
        machine.policy.isEnabled = false
        #expect(!machine.isLocked)
    }
}

@MainActor
final class FakePasteboard: PasteboardAccess {
    var changeCount = 0
    var contents: String?
    var concealedWrites = 0

    func writeConcealedString(_ string: String) -> Int {
        changeCount += 1
        concealedWrites += 1
        contents = string
        return changeCount
    }

    func currentString() -> String? { contents }

    func clearContents() {
        changeCount += 1
        contents = nil
    }

    /// Simulates the user copying something else.
    func userCopies(_ string: String) {
        changeCount += 1
        contents = string
    }
}

@Suite("Clipboard ownership")
@MainActor
struct ClipboardGuardTests {
    @Test("Clears only MacAuth's own, unchanged copy")
    func clearsOwnCopy() {
        let pasteboard = FakePasteboard()
        let guardian = ClipboardGuard(pasteboard: pasteboard)
        let ticket = guardian.copy("123456", scheduleClear: true)
        #expect(pasteboard.contents == "123456")
        #expect(guardian.clearIfOwned(ticket!))
        #expect(pasteboard.contents == nil)
    }

    @Test("Never removes newer user content")
    func respectsNewerContent() {
        let pasteboard = FakePasteboard()
        let guardian = ClipboardGuard(pasteboard: pasteboard)
        let ticket = guardian.copy("123456", scheduleClear: true)!
        pasteboard.userCopies("my important note")
        #expect(!guardian.clearIfOwned(ticket))
        #expect(pasteboard.contents == "my important note")
    }

    @Test("Same text copied again by the user is also left alone (change count moved)")
    func sameTextNewerCopy() {
        let pasteboard = FakePasteboard()
        let guardian = ClipboardGuard(pasteboard: pasteboard)
        let ticket = guardian.copy("123456", scheduleClear: true)!
        pasteboard.userCopies("123456")
        #expect(!guardian.clearIfOwned(ticket))
        #expect(pasteboard.contents == "123456")
    }

    @Test("A newer MacAuth copy supersedes the older ticket")
    func supersede() {
        let pasteboard = FakePasteboard()
        let guardian = ClipboardGuard(pasteboard: pasteboard)
        let old = guardian.copy("111111", scheduleClear: true)!
        let new = guardian.copy("222222", scheduleClear: true)!
        #expect(!guardian.clearIfOwned(old))
        #expect(pasteboard.contents == "222222")
        #expect(guardian.clearIfOwned(new))
    }

    @Test("No timed clear when disabled, but lock can still clear an owned copy")
    func lockClears() {
        let pasteboard = FakePasteboard()
        let guardian = ClipboardGuard(pasteboard: pasteboard)
        #expect(guardian.copy("123456", scheduleClear: false) == nil)
        #expect(guardian.clearOwnedNow())
        #expect(pasteboard.contents == nil)
        #expect(!guardian.clearOwnedNow())
    }

    @Test("Adopting a system copy only when it holds the expected code")
    func adopt() {
        let pasteboard = FakePasteboard()
        let guardian = ClipboardGuard(pasteboard: pasteboard)
        pasteboard.userCopies("999999")
        #expect(guardian.adoptSystemCopy(of: "123456") == nil)
        let ticket = guardian.adoptSystemCopy(of: "999999")
        #expect(ticket != nil)
        #expect(guardian.clearIfOwned(ticket!))
    }
}

@Suite("Timing, search, capture state, diagnostics")
struct SupportTests {
    @Test("Seconds remaining and boundaries")
    func timing() {
        let date = Date(timeIntervalSince1970: 59)
        #expect(CodeTiming.secondsRemaining(at: date, period: 30) == 1)
        #expect(CodeTiming.secondsRemaining(at: Date(timeIntervalSince1970: 60), period: 30) == 30)
        #expect(CodeTiming.step(at: date, period: 30) == 1)
        #expect(CodeTiming.fractionRemaining(at: Date(timeIntervalSince1970: 45), period: 30) == 0.5)
        #expect(CodeTiming.nextBoundary(after: date, periods: [30, 60]) == Date(timeIntervalSince1970: 60))
        #expect(CodeTiming.nextBoundary(after: Date(timeIntervalSince1970: 61), periods: [60, 45]) == Date(timeIntervalSince1970: 90))
    }

    @Test("Clock jump detection compares wall and monotonic time")
    func clockJump() {
        var detector = ClockJumpDetector()
        let start = ContinuousClock.now
        let wall = Date(timeIntervalSince1970: 1_000)
        #expect(detector.observe(wall: wall, monotonic: start) == nil)
        #expect(detector.observe(wall: wall.addingTimeInterval(1), monotonic: start.advanced(by: .seconds(1))) == nil)
        let jump = detector.observe(wall: wall.addingTimeInterval(3_602), monotonic: start.advanced(by: .seconds(2)))
        #expect(jump.map { abs($0 - 3_600) < 0.001 } == true)
    }

    @Test("Search matches issuer, account, group, and note; never secrets")
    func search() {
        let group = AccountGroup(name: "Work")
        let accounts = [
            AccountMetadata(issuer: "Café Bank", accountName: "alice@example.com", parameters: .totp(), note: "savings"),
            AccountMetadata(issuer: "Example", accountName: "bob", parameters: .totp(), groupID: group.id),
        ]
        let index = AccountSearchIndex(accounts: accounts, groups: [group])
        #expect(index.filter(accounts, query: "cafe").map(\.issuer) == ["Café Bank"])
        #expect(index.filter(accounts, query: "ALICE savings").count == 1)
        #expect(index.filter(accounts, query: "work").map(\.issuer) == ["Example"])
        #expect(index.filter(accounts, query: "  ").count == 2)
        #expect(index.filter(accounts, query: "zzz").isEmpty)
    }

    @Test("Sidebar selection filtering")
    func sidebar() {
        let now = Date()
        let old = AccountMetadata(issuer: "Old", accountName: "", parameters: .totp(), isFavorite: true,
                                  createdAt: now.addingTimeInterval(-30 * 86_400))
        let new = AccountMetadata(issuer: "New", accountName: "", parameters: .totp(), createdAt: now)
        #expect(SidebarSelection.favorites.includes(old, now: now))
        #expect(!SidebarSelection.favorites.includes(new, now: now))
        #expect(SidebarSelection.recentlyAdded.includes(new, now: now))
        #expect(!SidebarSelection.recentlyAdded.includes(old, now: now))
        #expect(!SidebarSelection.recentlyAdded.supportsReordering)
    }

    @Test("Capture authorization states")
    func captureStates() {
        typealias Inputs = CaptureAuthorizationInputs
        #expect(CaptureAuthorizationResolver.resolve(Inputs(preflightGranted: false, hasRequestedBefore: false)) == .notDetermined)
        #expect(CaptureAuthorizationResolver.resolve(Inputs(preflightGranted: false, hasRequestedBefore: true)) == .denied)
        #expect(CaptureAuthorizationResolver.resolve(Inputs(preflightGranted: false, hasRequestedBefore: true,
                                                            visitedSystemSettingsSinceRequest: true)) == .restartRequired)
        #expect(CaptureAuthorizationResolver.resolve(Inputs(preflightGranted: true, hasRequestedBefore: false)) == .allowed)
        #expect(CaptureAuthorizationResolver.resolve(Inputs(preflightGranted: true, hasRequestedBefore: true,
                                                            captureServiceAvailable: false)) == .temporarilyUnavailable)
    }

    @Test("Monograms and deterministic styles")
    func monograms() {
        #expect(AccountStyle.monogram(for: "Sample Bank") == "SB")
        #expect(AccountStyle.monogram(for: "example") == "E")
        #expect(AccountStyle.monogram(for: "") == "?")
        #expect(AccountStyle.deterministic(for: "GitHub") == AccountStyle.deterministic(for: "github"))
        #expect((0..<AccountStyle.paletteCount).contains(AccountStyle.deterministic(for: "x").paletteIndex))
    }

    @Test("Diagnostics report contains no sensitive sentinels")
    func diagnosticsRedaction() async throws {
        let secrets = InMemorySecretStore()
        let repository = AccountRepository(secrets: secrets, metadata: InMemoryMetadataStore())
        try await repository.load()
        let sentinelIssuer = "SENTINEL-ISSUER"
        let sentinelSecret = Array("SENTINEL-SECRET-4567".utf8)
        let account = try await repository.add(ProvisioningDraft(
            issuer: sentinelIssuer, accountName: "SENTINEL-ACCOUNT",
            secret: SecretBytes(copying: sentinelSecret), parameters: .totp(), source: .manualEntry
        ))
        let code = await repository.codes(for: [account.id], at: Date())
        guard case let .code(sentinelCode)? = code[account.id] else {
            Issue.record("no code")
            return
        }
        var ring = DiagnosticRing()
        for category in DiagnosticCategory.allCases { ring.record(DiagnosticEvent(category: category, code: -25300)) }
        let snapshot = await repository.snapshot()
        let report = DiagnosticsReport(
            appVersion: "1.0.0", buildNumber: "1", osVersion: "26.0", architecture: "arm64",
            captureAuthorization: .denied, privacyLockEnabled: true, keychainMode: "test",
            schemaVersion: 1, accountCount: snapshot.accounts.count, hotpCount: 0, groupCount: 0,
            missingSecretCount: 0, unlinkedSecretCount: 0, updateStatus: "not configured",
            recentEvents: ring.events
        ).render()
        for needle in [sentinelIssuer, "SENTINEL-ACCOUNT", "SENTINEL-SECRET", Base32.encode(bytes: sentinelSecret),
                       sentinelCode, "otpauth", "/Users/"] {
            #expect(!report.contains(needle), "\(needle)")
        }
        #expect(ring.events.count <= DiagnosticRing.capacity)
    }
}
