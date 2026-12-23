import AppKit
import Foundation
import MacAuthCore
import Observation

/// The single shared timeline for every visible code.
///
/// - One task ticks once per second, aligned to wall-clock seconds, and only
///   while at least one code is on screen and MacAuth is unlocked and visible.
/// - TOTP codes are regenerated only when an account's time step changes, in
///   one batch per tick; progress indicators read `now`.
/// - HOTP codes are shown only after an explicit "Generate Next Code".
/// - Nothing here is persisted; `clear()` drops every code on lock.
@MainActor
@Observable
final class CodeBoard {
    struct HOTPDisplay: Equatable {
        var code: String
        var counter: UInt64
        var expires: Date
    }

    static let hotpDisplayLifetime: TimeInterval = 120

    private(set) var now = Date()
    private(set) var codes: [UUID: String] = [:]
    private(set) var hotpCodes: [UUID: HOTPDisplay] = [:]
    private(set) var unavailable: [UUID: SecretStoreError] = [:]
    private(set) var clockChangeDetected = false

    @ObservationIgnored private var steps: [UUID: UInt64] = [:]
    @ObservationIgnored private var visibleCounts: [UUID: Int] = [:]
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var detector = ClockJumpDetector()
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var isAppVisible = true
    @ObservationIgnored private let repository: AccountRepository
    @ObservationIgnored var accountLookup: (UUID) -> AccountMetadata? = { _ in nil }
    @ObservationIgnored var diagnostics: DiagnosticsCenter?

    init(repository: AccountRepository) {
        self.repository = repository
    }

    // MARK: Visibility

    func rowAppeared(_ id: UUID) {
        visibleCounts[id, default: 0] += 1
        if visibleCounts[id] == 1, codes[id] == nil { scheduleRefresh() }
        updateTicking()
    }

    func rowDisappeared(_ id: UUID) {
        guard let count = visibleCounts[id] else { return }
        if count <= 1 { visibleCounts.removeValue(forKey: id) } else { visibleCounts[id] = count - 1 }
        updateTicking()
    }

    func setAppVisible(_ visible: Bool) {
        isAppVisible = visible
        if visible { now = Date(); scheduleRefresh() }
        updateTicking()
    }

    /// Called on lock: stop ticking and forget every code.
    func suspendAndClear() {
        isSuspended = true
        refreshTask?.cancel()
        codes.removeAll()
        hotpCodes.removeAll()
        unavailable.removeAll()
        steps.removeAll()
        updateTicking()
    }

    func resume() {
        isSuspended = false
        now = Date()
        scheduleRefresh()
        updateTicking()
    }

    func dismissClockHint() { clockChangeDetected = false }

    // MARK: Reading

    func code(for id: UUID) -> String? { codes[id] }

    /// Returns the current TOTP code, generating it on demand if the row
    /// hasn't been displayed yet (e.g. copy from the menu bar).
    func currentCode(for id: UUID) async -> String? {
        guard !isSuspended, let account = accountLookup(id) else { return nil }
        if account.parameters.type == .hotp { return hotpCodes[id]?.code }
        let date = Date()
        let step = CodeTiming.step(at: date, period: account.parameters.period)
        if steps[id] == step, let code = codes[id] { return code }
        let results = await repository.codes(for: [id], at: date)
        guard !isSuspended, case let .code(code)? = results[id] else { return nil }
        codes[id] = code
        steps[id] = step
        return code
    }

    /// Explicit HOTP generation. The repository persists the incremented
    /// counter before this returns a code.
    func generateHOTP(for id: UUID) async throws(RepositoryError) -> String {
        guard !isSuspended else { throw .notLoaded }
        let result = try await repository.generateNextHOTP(id)
        hotpCodes[id] = HOTPDisplay(
            code: result.code,
            counter: result.usedCounter,
            expires: Date().addingTimeInterval(Self.hotpDisplayLifetime)
        )
        updateTicking()
        return result.code
    }

    func concealHOTP(_ id: UUID) {
        hotpCodes.removeValue(forKey: id)
    }

    // MARK: Ticking

    private var shouldTick: Bool {
        !isSuspended && isAppVisible && (!visibleCounts.isEmpty || !hotpCodes.isEmpty)
    }

    private func updateTicking() {
        if shouldTick {
            guard tickTask == nil else { return }
            tickTask = Task { [weak self] in
                while !Task.isCancelled {
                    let current = Date().timeIntervalSince1970
                    let untilNextSecond = (current.rounded(.down) + 1) - current
                    try? await Task.sleep(for: .seconds(untilNextSecond) + .milliseconds(5))
                    guard let self, !Task.isCancelled else { return }
                    self.tick()
                }
            }
        } else {
            tickTask?.cancel()
            tickTask = nil
        }
    }

    private func tick() {
        let date = Date()
        now = date
        if let jump = detector.observe(wall: date, monotonic: .now), abs(jump) > ClockJumpDetector.threshold {
            clockChangeDetected = true
            diagnostics?.record(.clockJump)
            steps.removeAll()
        }
        let expired = hotpCodes.filter { $0.value.expires <= date }.map(\.key)
        for id in expired { hotpCodes.removeValue(forKey: id) }
        if expired.isEmpty == false { updateTicking() }

        let stale = visibleCounts.keys.filter { id in
            guard let account = accountLookup(id), account.parameters.type == .totp else { return false }
            return steps[id] != CodeTiming.step(at: date, period: account.parameters.period)
        }
        if !stale.isEmpty { scheduleRefresh(stale) }
    }

    private func scheduleRefresh(_ ids: [UUID]? = nil) {
        guard !isSuspended else { return }
        let targets = (ids ?? Array(visibleCounts.keys)).filter { accountLookup($0)?.parameters.type == .totp }
        guard !targets.isEmpty else { return }
        let previous = refreshTask
        refreshTask = Task { [weak self, repository] in
            await previous?.value
            let date = Date()
            let signpostID = Log.signposter.makeSignpostID()
            let state = Log.signposter.beginInterval("OTPBatchRefresh", id: signpostID)
            let results = await repository.codes(for: targets, at: date)
            Log.signposter.endInterval("OTPBatchRefresh", state)
            guard let self, !Task.isCancelled, !self.isSuspended else { return }
            self.apply(results, at: date)
        }
    }

    private func apply(_ results: [UUID: CodeResult], at date: Date) {
        guard !results.isEmpty else { return }
        var newCodes = codes
        var newUnavailable = unavailable
        for (id, result) in results {
            switch result {
            case let .code(code):
                newCodes[id] = code
                newUnavailable.removeValue(forKey: id)
                if let period = accountLookup(id)?.parameters.period {
                    steps[id] = CodeTiming.step(at: date, period: period)
                }
            case let .unavailable(error):
                newCodes.removeValue(forKey: id)
                newUnavailable[id] = error
            }
        }
        // Assign once so observers update once per batch.
        if newCodes != codes { codes = newCodes }
        if newUnavailable != unavailable { unavailable = newUnavailable }
        now = Date()
    }

    /// Clears cached codes after a parameter change so they regenerate.
    func invalidate(_ id: UUID) {
        steps.removeValue(forKey: id)
        codes.removeValue(forKey: id)
        hotpCodes.removeValue(forKey: id)
        if visibleCounts[id] != nil { scheduleRefresh([id]) }
    }
}
