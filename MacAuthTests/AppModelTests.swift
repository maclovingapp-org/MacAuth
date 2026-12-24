import Foundation
import MacAuthCore
import Testing
@testable import MacAuth

@MainActor
final class RecordingPasteboard: PasteboardAccess {
    var changeCount = 0
    var contents: String?
    var concealedWrites = 0

    func writeConcealedString(_ string: String) -> Int {
        concealedWrites += 1
        changeCount += 1
        contents = string
        return changeCount
    }

    func currentString() -> String? { contents }

    func clearContents() {
        changeCount += 1
        contents = nil
    }

    func userCopies(_ string: String) {
        changeCount += 1
        contents = string
    }
}

/// Builds an AppModel over in-memory stores and simulated system services.
@MainActor
struct ModelHarness {
    let model: AppModel
    let pasteboard = RecordingPasteboard()
    let secrets = InMemorySecretStore()
    let authenticator: SimulatedAuthenticator
    let captureAuthorization: SimulatedCaptureAuthorization

    init(lockEnabled: Bool = false, captureState: CaptureAuthorization = .allowed, authSucceeds: Bool = true,
         syncStore: (any SyncRecordStore)? = nil) {
        let suiteName = "MacAuth.Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let preferences = Preferences(defaults: defaults)
        preferences.lockPolicy = LockPolicy(isEnabled: lockEnabled)
        preferences.hasRequestedCaptureAccess = captureState == .denied || captureState == .restartRequired
        preferences.visitedCaptureSettings = captureState == .restartRequired
        authenticator = SimulatedAuthenticator(succeeds: authSucceeds)
        captureAuthorization = SimulatedCaptureAuthorization(state: captureState)
        model = AppModel(
            configuration: LaunchConfiguration(arguments: []),
            preferences: preferences,
            repository: AccountRepository(secrets: secrets, metadata: InMemoryMetadataStore()),
            authenticator: authenticator,
            captureAuthorization: captureAuthorization,
            capturer: SimulatedScreenCapture(payload: UITestFixtures.scanPayload),
            pasteboard: pasteboard,
            updates: UpdateService(enabled: false),
            keychainModeDescription: "test",
            syncStore: syncStore
        )
    }

    func addSample(_ issuer: String = "Example", secret: [UInt8] = Array("12345678901234567890".utf8),
                   parameters: OTPParameters = .totp()) async throws -> AccountMetadata {
        await model.vault.load()
        return try await model.vault.add(
            ProvisioningDraft(issuer: issuer, accountName: "qa@example.test", secret: SecretBytes(copying: secret),
                              parameters: parameters, source: .manualEntry),
            options: AddOptions()
        )
    }
}

@Suite("App workflows")
@MainActor
struct AppModelTests {
    @Test("Copy writes only the unspaced code and clears only MacAuth's own copy")
    func copyAndClear() async throws {
        let harness = ModelHarness()
        harness.model.preferences.clipboardClearDelay = .seconds15
        let account = try await harness.addSample()
        await harness.model.copyCode(for: account.id)
        let copied = try #require(harness.pasteboard.contents)
        #expect(copied.count == 6)
        #expect(!copied.contains(" "))

        // A newer user copy must survive MacAuth's lock-time clearing.
        harness.pasteboard.userCopies("user text")
        harness.model.lock.lockNow()
        #expect(harness.pasteboard.contents == "user text")
    }

    @Test("A ⌘C copy is concealed and cleared on lock, even with timed clearing off")
    func systemCopy() {
        let harness = ModelHarness()
        harness.model.preferences.clipboardClearDelay = .never
        harness.pasteboard.userCopies("123456")
        harness.model.adoptSystemCopy(of: "123456")
        #expect(harness.pasteboard.contents == "123456")
        #expect(harness.pasteboard.concealedWrites == 1)
        harness.model.lock.lockNow()
        #expect(harness.pasteboard.contents == nil)

        // Something else copied meanwhile is left alone.
        harness.pasteboard.userCopies("other text")
        harness.model.adoptSystemCopy(of: "123456")
        harness.model.lock.lockNow()
        #expect(harness.pasteboard.contents == "other text")
    }

    @Test("Locking clears codes, cached secrets, revealed keys, and sensitive sheets")
    func lockClears() async throws {
        let harness = ModelHarness()
        let account = try await harness.addSample()
        harness.model.codes.rowAppeared(account.id)
        _ = await harness.model.codes.currentCode(for: account.id)
        #expect(harness.model.codes.code(for: account.id) != nil)
        await harness.model.revealSecret(for: account.id)
        #expect(harness.model.revealedSecret != nil)
        harness.model.present(.manualEntry, in: nil)

        harness.model.lock.lockNow()
        #expect(harness.model.lock.isLocked)
        #expect(harness.model.codes.codes.isEmpty)
        #expect(harness.model.revealedSecret == nil)
        #expect(harness.model.presentation == nil)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await harness.model.vault.repository.cachedSecretCount == 0)
        #expect(await harness.model.vault.repository.codes(for: [account.id], at: Date()).isEmpty)

        // Locked: codes and reveal are refused.
        #expect(await harness.model.codes.currentCode(for: account.id) == nil)
        await harness.model.revealSecret(for: account.id)
        #expect(harness.model.revealedSecret == nil)
        await harness.model.copyCode(for: account.id)
        #expect(harness.pasteboard.contents == nil)
    }

    @Test("Unlock requires successful device-owner authentication")
    func unlock() async {
        let harness = ModelHarness(lockEnabled: true, authSucceeds: false)
        #expect(harness.model.lock.isLocked)
        await harness.model.lock.unlock()
        #expect(harness.model.lock.isLocked)
        #expect(harness.model.lock.lastFailure != nil)
        harness.authenticator.succeeds = true
        await harness.model.lock.unlock()
        #expect(!harness.model.lock.isLocked)
    }

    @Test("Reveal requires fresh authentication")
    func revealNeedsAuth() async throws {
        let harness = ModelHarness(authSucceeds: false)
        let account = try await harness.addSample()
        await harness.model.revealSecret(for: account.id)
        #expect(harness.model.revealedSecret == nil)
        harness.authenticator.succeeds = true
        await harness.model.revealSecret(for: account.id)
        #expect(harness.model.revealedSecret?.groupedKey == "GEZD GNBV GY3T QOJQ GEZD GNBV GY3T QOJQ")
    }

    @Test("Scan routes by permission state and never prompts at launch")
    func scanRouting() async {
        let notDetermined = ModelHarness(captureState: .notDetermined)
        #expect(notDetermined.model.capture.authorization == .notDetermined)
        notDetermined.model.beginScan(in: nil)
        guard case .scanEducation? = notDetermined.model.presentation?.sheet else {
            Issue.record("expected education sheet")
            return
        }

        let denied = ModelHarness(captureState: .denied)
        denied.model.beginScan(in: nil)
        guard case .captureRecovery? = denied.model.presentation?.sheet else {
            Issue.record("expected recovery sheet")
            return
        }
        #expect(denied.model.capture.authorization == .denied)

        let restart = ModelHarness(captureState: .restartRequired)
        #expect(restart.model.capture.authorization == .restartRequired)
    }

    @Test("Denied request leads to recovery; granting later works with Check Again")
    func permissionRecovery() async throws {
        let harness = ModelHarness(captureState: .notDetermined)
        await harness.model.vault.load()
        harness.model.continueToPermission(in: nil)
        guard case .captureRecovery? = harness.model.presentation?.sheet else {
            Issue.record("expected recovery after denial")
            return
        }
        harness.captureAuthorization.granted = true
        harness.model.recheckCaptureAccess(in: nil)
        #expect(harness.model.capture.authorization == .allowed)
        // The simulated capture then finds the fixture QR code and asks to confirm.
        for _ in 0..<50 where harness.model.presentation == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard case let .confirmSingle(pending)? = harness.model.presentation?.sheet else {
            Issue.record("expected confirmation")
            return
        }
        #expect(pending.draft.issuer == "Fixture Service")
    }

    @Test("Payload routing: single, duplicate, unrelated, invalid")
    func payloadRouting() async throws {
        let harness = ModelHarness()
        _ = try await harness.addSample()
        let uri = "otpauth://totp/Example:qa?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        await harness.model.handlePayloads([uri], noCodeMessage: "", in: nil)
        guard case let .confirmSingle(pending)? = harness.model.presentation?.sheet else {
            Issue.record("expected confirmation")
            return
        }
        #expect(pending.duplicate != nil)

        await harness.model.handlePayloads(["https://example.test"], noCodeMessage: "", in: nil)
        guard case let .message(message)? = harness.model.presentation?.sheet else {
            Issue.record("expected message")
            return
        }
        #expect(message.title == "Not an authenticator setup code")

        await harness.model.handlePayloads(["otpauth://totp/x?secret=1"], noCodeMessage: "", in: nil)
        guard case let .message(invalid)? = harness.model.presentation?.sheet else {
            Issue.record("expected message")
            return
        }
        #expect(!invalid.message.contains("secret=1"))
    }

    @Test("Several files are reviewed together; files without a code are named, repeats merged")
    func multiFileImport() async throws {
        let harness = ModelHarness()
        let first = "otpauth://totp/Alpha:a@example.test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Alpha"
        let second = "otpauth://totp/Beta:b@example.test?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Beta"
        await harness.model.handleScannedFiles([
            ScannedFile(name: "alpha.png", payloads: [first]),
            ScannedFile(name: "beta.png", payloads: [second, first]),
            ScannedFile(name: "link.png", payloads: ["https://example.test"]),
            ScannedFile(name: "broken.pdf", payloads: nil),
        ], in: nil)
        guard case let .confirmBatch(review)? = harness.model.presentation?.sheet else {
            Issue.record("expected one combined review")
            return
        }
        #expect(review.items.count == 2)
        #expect(review.title == "2 accounts found in 4 files")
        #expect(review.note?.contains("link.png") == true)
        #expect(review.note?.contains("broken.pdf") == true)
        #expect(review.note?.contains("alpha.png") == false)

        await harness.model.handleScannedFiles([
            ScannedFile(name: "one.png", payloads: []),
            ScannedFile(name: "two.png", payloads: nil),
        ], in: nil)
        guard case let .message(message)? = harness.model.presentation?.sheet else {
            Issue.record("expected a message when no file has a code")
            return
        }
        #expect(message.title == "No authenticator QR codes found")
        #expect(message.message.contains("one.png"))
    }

    @Test("Folders expand to the supported files directly inside them")
    func folderExpansion() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacAuthImport-\(UUID().uuidString)")
        let nested = folder.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["b.png", "a.jpg", "notes.txt", ".hidden.png"] {
            try Data([0]).write(to: folder.appendingPathComponent(name))
        }
        try Data([0]).write(to: nested.appendingPathComponent("deep.png"))
        let loose = folder.appendingPathComponent("b.png")
        let files = ImageLoader.expand([folder, loose]).map(\.lastPathComponent)
        #expect(files == ["a.jpg", "b.png", "b.png"])
    }

    @Test("iCloud sync carries adds, edits, groups and deletions between two Macs")
    func iCloudSync() async throws {
        let cloud = InMemorySyncStore()
        let first = ModelHarness(syncStore: cloud)
        let second = ModelHarness(syncStore: cloud)
        let account = try await first.addSample("Synced Mail")
        let group = try await first.model.vault.repository.createGroup(named: "Work")
        try await first.model.vault.repository.move([account.id], toGroup: group.id)
        await first.model.vault.refresh()

        #expect(await first.model.setSyncEnabled(true))
        await first.model.sync.syncNow()
        await second.model.vault.load()
        #expect(await second.model.setSyncEnabled(true))
        await second.model.sync.syncNow()

        let copy = try #require(second.model.vault.account(account.id))
        #expect(copy.issuer == "Synced Mail")
        #expect(copy.groupID == group.id)
        #expect(second.model.vault.groups.map(\.name) == ["Work"])
        let code = await second.model.vault.repository.codes(for: [account.id], at: Date(timeIntervalSince1970: 59))
        #expect(code[account.id] == .code("287082"))

        // An edit on the second Mac reaches the first.
        var edited = copy
        edited.issuer = "Renamed Mail"
        try await second.model.vault.updateDetails(edited)
        await second.model.sync.syncNow()
        await first.model.sync.syncNow()
        #expect(first.model.vault.account(account.id)?.issuer == "Renamed Mail")

        // A deletion on the first Mac removes it from the second, and it doesn't come back.
        try await first.model.vault.repository.markForDeletion([account.id])
        _ = await first.model.vault.repository.finalizeDeletion([account.id])
        await first.model.vault.refresh()
        await first.model.sync.syncNow()
        await second.model.sync.syncNow()
        #expect(second.model.vault.account(account.id) == nil)
        await first.model.sync.syncNow()
        #expect(first.model.vault.account(account.id) == nil)
    }

    @Test("Turning iCloud sync on needs authentication")
    func syncNeedsAuthentication() async throws {
        let harness = ModelHarness(authSucceeds: false, syncStore: InMemorySyncStore())
        await harness.model.vault.load()
        #expect(await harness.model.setSyncEnabled(true) == false)
        #expect(!harness.model.sync.isEnabled)
    }

    @Test("HOTP never advances on display; Copy & Advance advances exactly once")
    func hotp() async throws {
        let harness = ModelHarness()
        let account = try await harness.addSample(parameters: .hotp(counter: 0))
        harness.model.codes.rowAppeared(account.id)
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.model.vault.account(account.id)?.parameters.counter == 0)
        await harness.model.generateHOTP(for: account.id, copy: true)
        #expect(harness.pasteboard.contents == "755224")
        #expect(harness.model.vault.account(account.id)?.parameters.counter == 1)
    }

    @Test("Delete is undoable")
    func deleteUndo() async throws {
        let harness = ModelHarness()
        let account = try await harness.addSample()
        await harness.model.delete([account.id])
        #expect(harness.model.vault.accounts.isEmpty)
        harness.model.toasts.performUndo()
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.model.vault.accounts.map(\.id) == [account.id])
    }

    @Test("Diagnostics contain no names, secrets, or codes")
    func diagnostics() async throws {
        let harness = ModelHarness()
        let account = try await harness.addSample("SENTINEL-ISSUER")
        let code = await harness.model.codes.currentCode(for: account.id) ?? "no-code"
        let report = harness.model.diagnosticsReport().render()
        for needle in ["SENTINEL-ISSUER", "qa@example.test", "GEZDGNBV", code, "otpauth"] {
            #expect(!report.contains(needle))
        }
        #expect(report.contains("Accounts: 1"))
    }

    @Test("Synthetic seeding of 500 accounts stays responsive and searchable")
    func fiveHundred() async {
        let harness = ModelHarness()
        await harness.model.vault.load()
        let clock = ContinuousClock()
        let elapsed = await clock.measure {
            _ = await harness.model.vault.importEntries(UITestFixtures.syntheticEntries(count: 500))
        }
        #expect(harness.model.vault.accounts.count == 500)
        let searchElapsed = clock.measure {
            _ = harness.model.vault.accounts(in: .all, matching: "aurora user01")
        }
        #expect(searchElapsed < .milliseconds(16), "search took \(searchElapsed)")
        #expect(elapsed < .seconds(10), "import took \(elapsed)")
    }
}

@Suite("Configuration")
struct ConfigurationTests {
    @Test("Updates need a public key; this build carries one")
    func updateKey() {
        #expect(!UpdateService.hasPublicKey(in: [:]))
        #expect(!UpdateService.hasPublicKey(in: ["SUPublicEDKey": " "]))
        #expect(!UpdateService.hasPublicKey(in: ["SUPublicEDKey": "$(MACAUTH_SPARKLE_PUBLIC_KEY)"]))
        #expect(UpdateService.hasPublicKey(in: Bundle.main.infoDictionary))
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil)
    }

    @Test("This build reads its version from the bundle, not a hardcoded string")
    func version() {
        #expect(AppInfo.marketingVersion != "0")
        #expect(Int(AppInfo.buildNumber) != nil)
        #expect(AppInfo.bundleIdentifier == "com.macloving.macauth")
    }

    @Test("Launch arguments")
    func launchArguments() {
        let configuration = LaunchConfiguration(arguments: [
            "MacAuth", "-MacAuthUITesting", "YES", "-MacAuthSeedAccounts", "500", "-MacAuthCaptureState", "denied",
            "-MacAuthPrivacyLock", "YES",
        ])
        #expect(configuration.isUITesting)
        #expect(configuration.seedAccountCount == 500)
        #expect(configuration.simulatedCaptureAuthorization == .denied)
        #expect(configuration.privacyLockEnabled)
    }
}
