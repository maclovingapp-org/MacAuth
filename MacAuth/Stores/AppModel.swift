import AppKit
import Foundation
import MacAuthCore
import Observation
import UniformTypeIdentifiers

/// Root of MacAuth's app state. Composes the tested core (repository, lock
/// policy, clipboard guard) with system services, and owns the add, scan,
/// copy, reveal, and backup workflows.
@MainActor
@Observable
final class AppModel {
    let configuration: LaunchConfiguration
    let preferences: Preferences
    let vault: VaultStore
    let codes: CodeBoard
    let lock: LockController
    let capture: CaptureCoordinator
    let toasts = ToastCenter()
    let diagnostics = DiagnosticsCenter()
    let updates: UpdateService
    let sync: SyncService
    let keychainModeDescription: String

    /// The sheet currently shown, and the window that owns it.
    var presentation: WindowPresentation?
    private(set) var revealedSecret: RevealedSecret?
    /// Set after a successful add so the owning window can select and reveal it.
    private(set) var lastAdded: AddedEvent?
    private(set) var activeWindowID: UUID?

    @ObservationIgnored private let clipboard: ClipboardGuard
    @ObservationIgnored private var clearTask: Task<Void, Never>?
    @ObservationIgnored private var concealTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    static let backupContentType = UTType(exportedAs: "com.macloving.macauth.backup", conformingTo: .data)

    // MARK: Construction

    static func make(configuration: LaunchConfiguration = .current) -> AppModel {
        let defaults: UserDefaults
        if configuration.isUITesting, let suite = UserDefaults(suiteName: "MacAuth.UITests") {
            suite.removePersistentDomain(forName: "MacAuth.UITests")
            defaults = suite
        } else {
            defaults = .standard
        }
        let preferences = Preferences(defaults: defaults)
        if configuration.isUITesting {
            preferences.lockPolicy = LockPolicy(isEnabled: configuration.privacyLockEnabled)
        }

        let secrets: any SecretStore
        let metadata: any MetadataStore
        let keychainMode: String
        var syncStore: (any SyncRecordStore)?
        var syncUnavailable: String?
        if configuration.isUITesting {
            secrets = InMemorySecretStore()
            metadata = InMemoryMetadataStore()
            keychainMode = "in-memory (UI testing)"
            syncStore = InMemorySyncStore()
        } else {
            let mode = KeychainSecretStore.detectMode(bundleIdentifier: AppInfo.bundleIdentifier)
            secrets = KeychainSecretStore(bundleIdentifier: AppInfo.bundleIdentifier, mode: mode)
            keychainMode = mode.rawValue
            if mode == .dataProtection {
                syncStore = KeychainSyncStore(bundleIdentifier: AppInfo.bundleIdentifier)
            } else {
                syncUnavailable = "iCloud sync needs the copy of MacAuth from macloving.app"
            }
            do {
                metadata = SwiftDataMetadataStore(modelContainer: try MetadataContainerFactory.makeContainer(inMemory: false))
            } catch {
                Log.vault.error("Metadata store unavailable: \((error as NSError).code, privacy: .public)")
                metadata = UnavailableMetadataStore()
            }
        }

        let authenticator: any DeviceAuthenticating = configuration.isUITesting
            ? SimulatedAuthenticator(succeeds: configuration.authenticationSucceeds)
            : DeviceOwnerAuthenticator()

        let captureAuthorization: any CaptureAuthorizationProviding
        let capturer: any ScreenCapturing
        if configuration.isUITesting {
            captureAuthorization = SimulatedCaptureAuthorization(state: configuration.simulatedCaptureAuthorization ?? .allowed)
            capturer = SimulatedScreenCapture(payload: UITestFixtures.scanPayload)
        } else {
            captureAuthorization = SystemCaptureAuthorization()
            capturer = ScreenCaptureService()
        }
        if configuration.isUITesting, let state = configuration.simulatedCaptureAuthorization {
            preferences.hasRequestedCaptureAccess = state == .denied || state == .restartRequired
            preferences.visitedCaptureSettings = state == .restartRequired
        }

        return AppModel(
            configuration: configuration,
            preferences: preferences,
            repository: AccountRepository(secrets: secrets, metadata: metadata),
            authenticator: authenticator,
            captureAuthorization: captureAuthorization,
            capturer: capturer,
            pasteboard: SystemPasteboard(),
            updates: UpdateService(enabled: !configuration.isUITesting),
            keychainModeDescription: keychainMode,
            syncStore: syncStore,
            syncUnavailableReason: syncUnavailable
        )
    }

    init(
        configuration: LaunchConfiguration,
        preferences: Preferences,
        repository: AccountRepository,
        authenticator: any DeviceAuthenticating,
        captureAuthorization: any CaptureAuthorizationProviding,
        capturer: any ScreenCapturing,
        pasteboard: any PasteboardAccess,
        updates: UpdateService,
        keychainModeDescription: String,
        syncStore: (any SyncRecordStore)? = nil,
        syncUnavailableReason: String? = nil
    ) {
        self.configuration = configuration
        self.preferences = preferences
        self.vault = VaultStore(repository: repository)
        self.codes = CodeBoard(repository: repository)
        self.lock = LockController(policy: preferences.lockPolicy, authenticator: authenticator)
        self.capture = CaptureCoordinator(
            authorizationProvider: captureAuthorization,
            capturer: capturer,
            preferences: preferences
        )
        self.clipboard = ClipboardGuard(pasteboard: pasteboard)
        self.updates = updates
        self.keychainModeDescription = keychainModeDescription
        self.sync = SyncService(store: syncStore, unavailableReason: syncUnavailableReason, preferences: preferences, vault: vault)

        vault.diagnostics = diagnostics
        codes.diagnostics = diagnostics
        lock.diagnostics = diagnostics
        capture.diagnostics = diagnostics
        codes.accountLookup = { [weak vault = self.vault] id in vault?.account(id) }
        vault.onDeletionFailure = { [weak toasts = self.toasts] message in toasts?.warning(message) }
        vault.onChange = { [weak sync = self.sync] in sync?.changedLocally() }
        sync.isLocked = { [weak lock = self.lock] in lock?.isLocked ?? true }
        lock.onLock = { [weak self] in self?.didLock() }
        lock.onUnlock = { [weak self] in
            guard let self else { return }
            Task {
                await self.vault.repository.setLocked(false)
                self.codes.resume()
                self.sync.changedLocally()
            }
        }
    }

    /// Called once when the first window appears.
    func start() async {
        guard !started else { return }
        started = true
        let signpostID = Log.signposter.makeSignpostID()
        let state = Log.signposter.beginInterval("Launch", id: signpostID)
        if lock.isLocked {
            codes.suspendAndClear()
            await vault.repository.setLocked(true)
        }
        lock.startMonitoring()
        observeAppVisibility()
        await vault.load()
        if configuration.isUITesting, configuration.seedAccountCount > 0 {
            _ = await vault.importEntries(UITestFixtures.syntheticEntries(count: configuration.seedAccountCount))
        }
        sync.start()
        Log.signposter.endInterval("Launch", state)
    }

    func windowBecameActive(_ windowID: UUID) {
        activeWindowID = windowID
        sync.changedLocally()
    }

    // MARK: iCloud sync

    /// Turning sync on sends this Mac's secrets to iCloud Keychain, so it
    /// asks for Touch ID or the password first. Turning it off never does.
    @discardableResult
    func setSyncEnabled(_ enabled: Bool) async -> Bool {
        guard enabled != preferences.syncEnabled else { return true }
        if enabled {
            guard sync.unavailableReason == nil else { return false }
            guard await lock.authorizeSensitiveAction("turn on iCloud sync") else { return false }
            sync.setEnabled(true)
            toasts.success("iCloud sync is on", systemImage: "icloud.fill")
        } else {
            sync.setEnabled(false)
        }
        return true
    }

    // MARK: Lock

    private func didLock() {
        codes.suspendAndClear()
        Task { await vault.repository.setLocked(true) }
        if preferences.clearClipboardOnLock { clipboard.clearOwnedNow() }
        revealedSecret = nil
        concealTask?.cancel()
        if presentation?.sheet.holdsSensitiveState == true { presentation = nil }
    }

    /// Turning Privacy Lock off (or weakening it) while locked requires
    /// unlocking first, so Settings can't be used to bypass the lock.
    func setLockPolicy(_ policy: LockPolicy) {
        guard lock.isLocked, policy != preferences.lockPolicy else {
            preferences.lockPolicy = policy
            lock.updatePolicy(policy)
            return
        }
        Task {
            await lock.unlock()
            guard !lock.isLocked else { return }
            preferences.lockPolicy = policy
            lock.updatePolicy(policy)
        }
    }

    private func observeAppVisibility() {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.codes.setAppVisible(false) }
        }
        _ = center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.codes.setAppVisible(true) }
        }
        _ = center.addObserver(forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.codes.setAppVisible(NSApp.occlusionState.contains(.visible))
            }
        }
    }

    // MARK: Presentation

    func present(_ sheet: WindowSheet, in windowID: UUID?) {
        // Async flows (scan, import, paste) may finish after MacAuth locked.
        if lock.isLocked, sheet.holdsSensitiveState { return }
        presentation = WindowPresentation(windowID: windowID ?? activeWindowID, sheet: sheet)
    }

    func dismissPresentation() {
        presentation = nil
    }

    func showMessage(_ title: String, _ message: String, systemImage: String = "exclamationmark.triangle",
                     offersAlternatives: Bool = false, in windowID: UUID?) {
        present(.message(MessageSheet(title: title, message: message, systemImage: systemImage,
                                      offersAlternatives: offersAlternatives)), in: windowID)
    }

    // MARK: Scan from Screen

    func beginScan(in windowID: UUID?) {
        guard !lock.isLocked else { return }
        capture.refreshAuthorization()
        switch capture.authorization {
        case .allowed:
            runCapture(in: windowID)
        case .notDetermined:
            present(.scanEducation, in: windowID)
        case .denied, .restartRequired, .temporarilyUnavailable:
            present(.captureRecovery, in: windowID)
        }
    }

    /// "Continue to macOS Permission" on the education sheet.
    func continueToPermission(in windowID: UUID?) {
        dismissPresentation()
        if capture.requestAccess() {
            runCapture(in: windowID)
        } else {
            present(.captureRecovery, in: windowID)
        }
    }

    /// "Check Again" on the recovery sheet.
    func recheckCaptureAccess(in windowID: UUID?) {
        capture.refreshAuthorization()
        if capture.authorization == .allowed {
            dismissPresentation()
            runCapture(in: windowID)
        }
    }

    private func runCapture(in windowID: UUID?) {
        Task {
            switch await capture.capture() {
            case let .success(payloads):
                await handlePayloads(payloads, noCodeMessage: "MacAuth didn’t find a QR code in what you selected. Make sure the whole code is visible and not cut off, then try again.", in: windowID)
            case .failure(.cancelled), .failure(.busy):
                break
            case .failure(.permissionDenied):
                present(.captureRecovery, in: windowID)
            case .failure(.pickerUnavailable):
                showMessage("Screen scanning isn’t available right now",
                            "macOS couldn’t open the screen picker. Your accounts are unaffected. You can import or paste a QR image instead.",
                            offersAlternatives: true, in: windowID)
            case .failure:
                showMessage("Couldn’t read the screen",
                            "MacAuth couldn’t capture the selected content. Nothing was saved. Try again, or import a QR image instead.",
                            offersAlternatives: true, in: windowID)
            }
        }
    }

    // MARK: Import QR image / paste

    func importQRImage(in windowID: UUID?) {
        guard !lock.isLocked else { return }
        let panel = NSOpenPanel()
        panel.title = "Import QR Images"
        panel.message = "Choose images, PDFs or a folder with authenticator QR codes. They’re read on this Mac and not kept."
        panel.prompt = "Import"
        panel.allowedContentTypes = ImageLoader.supportedTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        importQRImages(at: panel.urls, in: windowID)
    }

    /// Imports several images, PDFs or folders together. One file keeps the
    /// single-file messages; several are reviewed in one combined list.
    func importQRImages(at urls: [URL], in windowID: UUID?) {
        guard !lock.isLocked else { return }
        let files = ImageLoader.expand(urls)
        if files.count == 1, urls.count == 1, let url = files.first {
            importQRImage(at: url, in: windowID)
            return
        }
        guard !files.isEmpty else {
            showMessage("No images found", "MacAuth can read PNG, JPEG, HEIC, TIFF, and PDF files. Nothing was imported.",
                        systemImage: "photo", in: windowID)
            return
        }
        Task {
            var results: [ScannedFile] = []
            for url in files {
                let payloads = try? await ImageLoader.detectPayloads(in: url)
                results.append(ScannedFile(name: url.lastPathComponent, payloads: payloads))
            }
            await handleScannedFiles(results, in: windowID)
        }
    }

    /// Combines what was found in several files into one review. Files with no
    /// authenticator code are named in a note instead of stopping the import.
    func handleScannedFiles(_ files: [ScannedFile], in windowID: UUID?) async {
        guard !lock.isLocked else { return }
        var combined = QRInterpretation()
        var problems: [String] = []
        for file in files {
            guard let payloads = file.payloads else {
                problems.append(file.name)
                continue
            }
            let interpretation = QRPayloadInterpreter.interpret(payloads)
            if interpretation.isEmpty {
                problems.append(file.name)
                continue
            }
            for draft in interpretation.drafts where !combined.drafts.contains(where: {
                $0.parameters == draft.parameters && $0.secret.constantTimeEquals(draft.secret)
            }) {
                combined.drafts.append(draft)
            }
            combined.migrations += interpretation.migrations
        }
        guard !combined.isEmpty else {
            diagnostics.record(.qrNotFound)
            showMessage("No authenticator QR codes found",
                        "MacAuth didn’t find a setup code in \(Self.fileList(problems)). Try sharper screenshots that show each entire code.",
                        systemImage: "qrcode.viewfinder", offersAlternatives: true, in: windowID)
            return
        }
        let note = problems.isEmpty ? nil
            : "\(problems.count == 1 ? "1 file had" : "\(problems.count) files had") no authenticator QR code and \(problems.count == 1 ? "was" : "were") skipped: \(Self.fileList(problems))."
        await presentCandidates(combined, fileCount: files.count, note: note, in: windowID)
    }

    private static func fileList(_ names: [String]) -> String {
        let shown = names.prefix(5).joined(separator: ", ")
        return names.count > 5 ? "\(shown) and \(names.count - 5) more" : shown
    }

    func importQRImage(at url: URL, in windowID: UUID?) {
        Task {
            do {
                let payloads = try await ImageLoader.detectPayloads(in: url)
                await handlePayloads(payloads, noCodeMessage: "MacAuth didn’t find a QR code in that file. Try a sharper screenshot that shows the entire code.", in: windowID)
            } catch {
                diagnostics.record(.qrNotFound)
                showMessage("Couldn’t open that file", "MacAuth can read PNG, JPEG, HEIC, TIFF, and PDF files. Nothing was imported.", in: windowID)
            }
        }
    }

    func handleDroppedFile(_ url: URL, in windowID: UUID?) {
        handleDroppedFiles([url], in: windowID)
    }

    /// A dropped backup restores; dropped images, PDFs and folders import together.
    func handleDroppedFiles(_ urls: [URL], in windowID: UUID?) {
        guard !lock.isLocked, !urls.isEmpty else { return }
        if let backup = urls.first(where: { $0.pathExtension.lowercased() == BackupArchive.fileExtension }) {
            present(.restoreBackup(backup), in: windowID)
        } else {
            importQRImages(at: urls, in: windowID)
        }
    }

    /// Reads the pasteboard only because the user chose Paste.
    func pasteSetupCode(in windowID: UUID?) {
        guard !lock.isLocked else { return }
        let pasteboard = NSPasteboard.general
        if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           ProvisioningParser.looksLikeProvisioning(text) {
            Task { await handlePayloads([text], noCodeMessage: "", in: windowID) }
            return
        }
        if let image = NSImage(pasteboard: pasteboard) {
            Task {
                do {
                    let payloads = try await ImageLoader.detectPayloads(in: image)
                    await handlePayloads(payloads, noCodeMessage: "MacAuth didn’t find a QR code in the copied image.", in: windowID)
                } catch {
                    showMessage("Couldn’t read the copied image", "Nothing was imported.", in: windowID)
                }
            }
            return
        }
        showMessage("Nothing to paste",
                    "Copy a QR code image or an “otpauth://” setup link first, then choose Paste again.",
                    systemImage: "doc.on.clipboard", in: windowID)
    }

    // MARK: Payload handling

    func handlePayloads(_ payloads: [String], noCodeMessage: String, in windowID: UUID?) async {
        guard !lock.isLocked else { return }
        let interpretation = QRPayloadInterpreter.interpret(payloads)
        guard !interpretation.isEmpty else {
            if let error = interpretation.firstError {
                diagnostics.record(.provisioningInvalid)
                showMessage(error.title, error.message, in: windowID)
            } else if interpretation.unrelatedCount > 0 {
                diagnostics.record(.qrUnrelated)
                showMessage("Not an authenticator setup code",
                            "The QR code MacAuth found is for something else, such as a website link. Look for the code shown when you turn on two-factor authentication.",
                            systemImage: "qrcode", in: windowID)
            } else {
                diagnostics.record(.qrNotFound)
                showMessage("No QR code found", noCodeMessage, systemImage: "qrcode.viewfinder",
                            offersAlternatives: true, in: windowID)
            }
            return
        }

        await presentCandidates(interpretation, fileCount: 1, note: nil, in: windowID)
    }

    /// Shows one account for confirmation, or a combined list for several.
    private func presentCandidates(_ interpretation: QRInterpretation, fileCount: Int, note: String?, in windowID: UUID?) async {
        let migrationDrafts = interpretation.migrations.flatMap(\.drafts)
        let allDrafts = interpretation.drafts + migrationDrafts
        if allDrafts.count == 1, interpretation.migrations.isEmpty, note == nil, let draft = allDrafts.first {
            let duplicate = await vault.duplicate(of: draft)
            present(.confirmSingle(PendingAccount(draft: draft, duplicate: duplicate)), in: windowID)
            return
        }

        var items: [BatchReview.Item] = []
        for draft in allDrafts {
            let duplicate = await vault.duplicate(of: draft)
            items.append(BatchReview.Item(draft: draft, duplicate: duplicate, isSelected: duplicate == nil))
        }
        // Position in a multi-part transfer only makes sense for a single transfer code.
        let batch = interpretation.migrations.count == 1 ? interpretation.migrations.first?.batch : nil
        let accounts = "\(allDrafts.count) \(allDrafts.count == 1 ? "account" : "accounts")"
        let title = if fileCount > 1 {
            "\(accounts) found in \(fileCount) files"
        } else if interpretation.migrations.isEmpty {
            "\(allDrafts.count) setup codes found"
        } else {
            "Transfer code with \(accounts)"
        }
        present(.confirmBatch(BatchReview(
            title: title,
            items: items,
            batch: batch,
            skippedUnsupported: interpretation.migrations.reduce(0) { $0 + $1.skippedUnsupported },
            skippedDuplicateInCode: interpretation.migrations.reduce(0) { $0 + $1.skippedDuplicate },
            note: note
        )), in: windowID)
    }

    /// Saves a confirmed single account.
    func confirmAdd(_ draft: ProvisioningDraft, options: AddOptions, in windowID: UUID?) async -> String? {
        do {
            let account = try await vault.add(draft, options: options)
            dismissPresentation()
            lastAdded = AddedEvent(accountID: account.id, windowID: windowID)
            toasts.show(Toast(title: "Added securely", systemImage: "checkmark.shield.fill", style: .success, duration: .seconds(2.5)))
            return nil
        } catch {
            return error.message
        }
    }

    func confirmBatch(_ review: BatchReview, groupID: UUID?, in windowID: UUID?) async {
        let selected = review.items.filter(\.isSelected)
        var summary = await vault.importEntries(selected.map { BackupEntry(draft: $0.draft) })
        let duplicates = review.items.filter { $0.duplicate != nil && !$0.isSelected }.count
        summary.skippedDuplicates += duplicates
        summary.cancelled += review.items.count - selected.count - duplicates
        summary.invalid += review.skippedUnsupported
        summary.skippedDuplicates += review.skippedDuplicateInCode
        if let groupID, !summary.addedIDs.isEmpty {
            try? await vault.move(Set(summary.addedIDs), toGroup: groupID)
        }
        var note: String?
        if let batch = review.batch, !batch.isFinal {
            note = "This was code \(batch.displayPosition) of \(batch.batchSize). Scan the remaining transfer codes to finish moving your accounts."
        }
        if review.skippedUnsupported > 0 {
            let skipped = "\(review.skippedUnsupported) \(review.skippedUnsupported == 1 ? "account uses" : "accounts use") settings MacAuth doesn’t support (such as MD5) and \(review.skippedUnsupported == 1 ? "was" : "were") skipped."
            note = [note, skipped].compactMap { $0 }.joined(separator: " ")
        }
        present(.importReport(ImportReport(title: "Import complete", summary: summary, note: note)), in: windowID)
        if let first = summary.addedIDs.first { lastAdded = AddedEvent(accountID: first, windowID: windowID) }
    }

    // MARK: Copy

    func copyCode(for id: UUID) async {
        guard !lock.isLocked, let account = vault.account(id) else { return }
        let code: String?
        if account.parameters.type == .hotp {
            code = codes.hotpCodes[id]?.code
            if code == nil {
                toasts.info("Generate a code first")
                return
            }
        } else {
            code = await codes.currentCode(for: id)
        }
        guard let code else {
            toasts.warning("Code unavailable — the Keychain may be locked")
            return
        }
        writeToClipboard(code, clearAfter: preferences.clipboardClearDelay.duration)
        toasts.success("Copied", systemImage: "doc.on.doc.fill")
        vault.markUsed(id)
    }

    /// HOTP "Copy & Advance": generates the next code (persisting the counter
    /// first), then copies it.
    func generateHOTP(for id: UUID, copy: Bool) async {
        guard !lock.isLocked else { return }
        do {
            let code = try await codes.generateHOTP(for: id)
            await vault.refresh()
            if copy {
                writeToClipboard(code, clearAfter: preferences.clipboardClearDelay.duration)
                toasts.success("Copied — counter advanced", systemImage: "doc.on.doc.fill")
                vault.markUsed(id)
            }
        } catch {
            toasts.warning(error.message)
        }
    }

    /// Takes over a ⌘C copy performed by SwiftUI: writes it again marked as
    /// concealed (SwiftUI's copy isn't, so clipboard managers would keep it),
    /// and remembers it so locking, quitting or the timer can clear it.
    func adoptSystemCopy(of code: String) {
        guard clipboard.adoptSystemCopy(of: code) != nil else { return }
        writeToClipboard(code, clearAfter: preferences.clipboardClearDelay.duration)
    }

    private func writeToClipboard(_ value: String, clearAfter delay: Duration?) {
        let ticket = clipboard.copy(value, scheduleClear: delay != nil)
        if let ticket, let delay { scheduleClear(ticket, after: delay) }
    }

    private func scheduleClear(_ ticket: ClipboardGuard.Ticket, after delay: Duration) {
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.clipboard.clearIfOwned(ticket)
        }
    }

    // MARK: Sensitive: reveal and copy setup key

    func revealSecret(for id: UUID) async {
        guard await lock.authorizeSensitiveAction("show the setup key for this account"), !lock.isLocked else { return }
        do {
            let secret = try await vault.repository.revealSecret(id)
            guard !lock.isLocked else { return }
            revealedSecret = RevealedSecret(accountID: id, groupedKey: Base32.encode(secret, grouped: true))
            concealTask?.cancel()
            concealTask = Task { [weak self] in
                try? await Task.sleep(for: RevealedSecret.lifetime)
                guard !Task.isCancelled else { return }
                self?.revealedSecret = nil
            }
        } catch {
            toasts.warning(error.message)
        }
    }

    func concealSecret() {
        concealTask?.cancel()
        revealedSecret = nil
    }

    func copySecret(for id: UUID) async {
        guard await lock.authorizeSensitiveAction("copy the setup key for this account"), !lock.isLocked else { return }
        do {
            let secret = try await vault.repository.revealSecret(id)
            guard !lock.isLocked else { return }
            // Setup keys are always cleared from the clipboard after a minute.
            writeToClipboard(Base32.encode(secret), clearAfter: .seconds(60))
            toasts.success("Setup key copied — clears in 1 minute", systemImage: "key.fill")
        } catch {
            toasts.warning(error.message)
        }
    }

    // MARK: Delete with Undo

    func delete(_ ids: Set<UUID>) async {
        guard !ids.isEmpty, !lock.isLocked else { return }
        // Bulk deletion is destructive enough to require fresh authentication.
        if ids.count > 1 {
            guard await lock.authorizeSensitiveAction("delete \(ids.count) accounts") else { return }
        }
        do {
            try await vault.delete(ids)
            var title = ids.count == 1 ? "Account deleted" : "\(ids.count) accounts deleted"
            if sync.isEnabled { title += " on all Macs" }
            toasts.show(
                Toast(title: title, systemImage: "trash", style: .undo(actionTitle: "Undo"), duration: VaultStore.undoWindow),
                undo: { [weak self] in Task { await self?.vault.undoDeletion() } }
            )
        } catch {
            toasts.warning(error.message)
        }
    }

    /// Finishes pending deletions before quitting.
    func prepareForTermination() async {
        await vault.finalizePendingDeletion()
        if preferences.clearClipboardOnLock { clipboard.clearOwnedNow() }
    }

    // MARK: Backup

    func exportBackup(password: String) async -> String? {
        guard password.count >= BackupArchive.minimumPasswordLength else {
            return BackupArchive.ArchiveError.passwordTooShort.message
        }
        let panel = NSSavePanel()
        panel.title = "Export Encrypted Backup"
        panel.message = "This file contains the secret keys for your two-factor accounts, encrypted with your backup password."
        panel.allowedContentTypes = [Self.backupContentType]
        panel.nameFieldStringValue = "MacAuth Backup \(Date().formatted(.iso8601.year().month().day())).\(BackupArchive.fileExtension)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard await lock.authorizeSensitiveAction("export an encrypted backup of your accounts") else {
            return "Backup canceled. Nothing was written."
        }

        let entries: [BackupEntry]
        do {
            entries = try await vault.repository.backupEntries()
        } catch {
            diagnostics.record(.backupFailed)
            return error.message
        }
        var passwordBytes = Array(password.utf8)
        let passwordSecret = SecretBytes(consuming: &passwordBytes)
        let version = AppInfo.versionDescription
        let result: Result<Data, BackupArchive.ArchiveError> = await Task.detached(priority: .userInitiated) {
            let iterations = PasswordKDF.calibratedIterations()
            do throws(BackupArchive.ArchiveError) {
                return .success(try BackupArchive.seal(entries, password: passwordSecret, iterations: iterations, creatorVersion: version))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case let .success(data):
            do {
                try data.write(to: url, options: [.atomic])
                toasts.success("Encrypted backup saved", systemImage: "lock.doc.fill")
                return nil
            } catch {
                diagnostics.record(.backupFailed)
                return "MacAuth couldn’t write the backup to that location. Nothing was saved."
            }
        case let .failure(error):
            diagnostics.record(.backupFailed)
            return error.message
        }
    }

    func chooseBackupToRestore(in windowID: UUID?) {
        let panel = NSOpenPanel()
        panel.title = "Restore from Backup"
        panel.allowedContentTypes = [Self.backupContentType, .data]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        present(.restoreBackup(url), in: windowID)
    }

    /// Decrypts and merges a backup. Returns an error message, or nil on success.
    func restoreBackup(from url: URL, password: String, in windowID: UUID?) async -> String? {
        let data: Data
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > BackupArchive.maximumFileBytes {
            return BackupArchive.ArchiveError.tooLarge.message
        }
        do {
            data = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            return "MacAuth couldn’t read that file."
        }
        var passwordBytes = Array(password.utf8)
        let passwordSecret = SecretBytes(consuming: &passwordBytes)
        let result: Result<BackupContents, BackupArchive.ArchiveError> = await Task.detached(priority: .userInitiated) {
            do throws(BackupArchive.ArchiveError) {
                return .success(try BackupArchive.open(data, password: passwordSecret))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case let .success(contents):
            let summary = await vault.importEntries(contents.entries)
            present(.importReport(ImportReport(title: "Backup restored", summary: summary, note: nil)), in: windowID)
            if let first = summary.addedIDs.first { lastAdded = AddedEvent(accountID: first, windowID: windowID) }
            return nil
        case let .failure(error):
            diagnostics.record(.restoreFailed)
            return error.message
        }
    }

    // MARK: Diagnostics

    func diagnosticsReport() -> DiagnosticsReport {
        let accounts = vault.accounts
        return DiagnosticsReport(
            appVersion: AppInfo.marketingVersion,
            buildNumber: AppInfo.buildNumber,
            osVersion: AppInfo.osVersion,
            architecture: AppInfo.architecture,
            captureAuthorization: capture.authorization,
            privacyLockEnabled: preferences.lockPolicy.isEnabled,
            keychainMode: keychainModeDescription,
            schemaVersion: MetadataContainerFactory.schemaVersion,
            accountCount: accounts.count,
            hotpCount: accounts.filter { $0.parameters.type == .hotp }.count,
            groupCount: vault.groups.count,
            missingSecretCount: vault.snapshot.missingSecretIDs.count,
            unlinkedSecretCount: vault.reconciliation?.unlinkedSecretCount ?? 0,
            updateStatus: updates.status.summary,
            recentEvents: diagnostics.ring.events
        )
    }

    /// Whether to show the one-time "keep your recovery codes" reminder.
    var showsRecoveryReminder: Bool {
        !preferences.dismissedRecoveryReminder && vault.accounts.count >= 3
    }
}

struct AddedEvent: Equatable {
    var accountID: UUID
    var windowID: UUID?
    var token = UUID()
}

/// Used when the metadata database cannot be opened. Every call fails, so the
/// repository reports the problem instead of writing secrets without metadata.
actor UnavailableMetadataStore: MetadataStore {
    func fetchAll() async throws -> MetadataSnapshot { throw MetadataStoreError("unavailable") }
    func upsert(accounts: [AccountMetadata]) async throws { throw MetadataStoreError("unavailable") }
    func deleteAccounts(ids: Set<UUID>) async throws { throw MetadataStoreError("unavailable") }
    func upsert(groups: [AccountGroup]) async throws { throw MetadataStoreError("unavailable") }
    func deleteGroups(ids: Set<UUID>) async throws { throw MetadataStoreError("unavailable") }
}
