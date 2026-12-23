import AppKit
import MacAuthCore
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    /// UI testing only: asks a piece of the main screen to open its menu or dialog.
    static let macAuthPreviewScreen = Notification.Name("MacAuthPreviewScreen")
}

/// Which account's letter is open.
struct LetterRequest: Identifiable, Equatable {
    var id: UUID
}

/// The main screen: MacAuth's name, search, filter pills, the stack of envelopes
/// and a floating wax toolbar.
struct StackScreen: View {
    let windowID: UUID
    @Environment(AppModel.self) private var model
    @Environment(SealOverlayCenter.self) private var overlay
    @Environment(\.openWindow) private var openWindow
    @SceneStorage("MacAuth.sidebar") private var filterStorage = "all"
    @State private var selection = Set<UUID>()
    @State private var letter: LetterRequest?
    @State private var query = ""
    @State private var debouncedQuery = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            AccountStack(
                windowID: windowID,
                filter: filter,
                query: debouncedQuery,
                selection: $selection,
                letter: $letter
            )
        }
        .overlay(alignment: .bottom) {
            if selection.count > 1 {
                SelectionBar(ids: selection) { selection = [] }
            } else {
                StackToolbar(windowID: windowID)
            }
        }
        .sealSheet(item: $letter) { request in
            AccountLetter(accountID: request.id, windowID: windowID) { letter = nil }
        }
        .task(id: query) {
            // Debounce so typing never re-filters on every keystroke.
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            debouncedQuery = query
        }
        .focusedSceneValue(\.selectedAccountIDs, selection)
        .focusedSceneValue(\.focusSearch, { searchFocused = true })
        .focusedSceneValue(\.toggleInspector, {
            if letter != nil { letter = nil } else if selection.count == 1, let id = selection.first { letter = LetterRequest(id: id) }
        })
        .onChange(of: model.lastAdded) { _, event in
            guard let event, event.windowID == windowID || event.windowID == nil else { return }
            if let account = model.vault.account(event.accountID), !filter.includes(account, now: Date()) {
                filterStorage = "all"
            }
            query = ""
            selection = [event.accountID]
        }
        .onChange(of: model.vault.snapshot.accounts.map(\.id)) { _, ids in
            // Drop selections for accounts that no longer exist.
            let valid = selection.intersection(ids)
            if valid != selection { selection = valid }
            if let open = letter, !ids.contains(open.id) { letter = nil }
        }
        .navigationTitle("MacAuth")
        .task { await openPreviewScreen() }
    }

    /// UI testing only: opens one screen so it can be captured for review.
    private func openPreviewScreen() async {
        guard let screen = model.configuration.previewScreen else { return }
        try? await Task.sleep(for: .milliseconds(900))
        let first = model.vault.accounts(in: .all, matching: "").first
        switch screen {
        case "letter": if let first { letter = LetterRequest(id: first.id) }
        case "manual": model.present(.manualEntry, in: windowID)
        case "scan": model.beginScan(in: windowID)
        case "export": model.present(.exportBackup, in: windowID)
        case "multiImport":
            await model.handleScannedFiles([
                ScannedFile(name: "work-mail.png", payloads: [UITestFixtures.scanPayload]),
                ScannedFile(name: "bank.png", payloads: ["otpauth://totp/Sample%20Bank:you@example.test?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Sample%20Bank"]),
                ScannedFile(name: "receipt.jpg", payloads: []),
            ], in: windowID)
        case "contextMenu":
            if let first {
                overlay.showMenu(at: CGRect(x: 120, y: 330, width: 0, height: 0),
                                 items: AccountMenu.items(for: [first.id], model: model, windowID: windowID) {}, atPoint: true)
            }
        case "newGroup", "addMenu", "moreMenu":
            NotificationCenter.default.post(name: .macAuthPreviewScreen, object: screen)
        case let value where value.hasPrefix("settings"):
            openWindow(id: "settings")
        default: break
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                AppIconImage(size: 34)
                    .shadow(color: Seal.shadow, radius: 3, y: 2)
                Text("MacAuth")
                    .font(Seal.serif(38, relativeTo: .largeTitle))
                    .foregroundStyle(Seal.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(countText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Seal.ink2)
                    .monospacedDigit()
            }
            SealSearchField(text: $query, focus: $searchFocused)
            FilterPills(selection: filterBinding)
        }
        .padding(.horizontal, Seal.gutter)
        .padding(.top, 40)
        .padding(.bottom, 10)
        .background(Seal.desk)
        // Envelopes scrolling under the header fade into the desk instead of
        // stopping at a hard line.
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [Seal.desk, Seal.desk.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: Self.fadeHeight)
                .offset(y: Self.fadeHeight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .zIndex(2)
    }

    static let fadeHeight: CGFloat = 30

    private var countText: String {
        let count = model.vault.accounts(in: filter, matching: debouncedQuery).count
        if !debouncedQuery.isEmpty { return count == 1 ? "1 match" : "\(count) matches" }
        return count == 1 ? "1 account" : "\(count) accounts"
    }

    // MARK: Filter

    private var filter: SidebarSelection {
        switch filterStorage {
        case "favorites": return .favorites
        case "recent": return .recentlyAdded
        case let value where value.hasPrefix("group:"):
            if let id = UUID(uuidString: String(value.dropFirst(6))), model.vault.group(id) != nil {
                return .group(id)
            }
            return .all
        default: return .all
        }
    }

    private var filterBinding: Binding<SidebarSelection> {
        Binding(
            get: { filter },
            set: { newValue in
                switch newValue {
                case .all: filterStorage = "all"
                case .favorites: filterStorage = "favorites"
                case .recentlyAdded: filterStorage = "recent"
                case let .group(id): filterStorage = "group:\(id.uuidString)"
                }
            }
        )
    }
}

// MARK: - Filter pills

/// All, Favorites, Recent and each group, as paper pills. The last pill makes a group.
private struct FilterPills: View {
    @Binding var selection: SidebarSelection
    @Environment(AppModel.self) private var model
    @Environment(SealOverlayCenter.self) private var overlay

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                pill("All", .all)
                pill("Favorites", .favorites)
                pill("Recent", .recentlyAdded)
                ForEach(model.vault.groups) { group in
                    pill(group.name, .group(group.id))
                        .sealContextMenu {
                            [
                                .action("Rename Group…", symbol: "pencil") { rename(group) },
                                .action("Delete Group", symbol: "trash", destructive: true) { delete(group) },
                            ]
                        }
                }
                Button {
                    newGroup()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Seal.ink2)
                        .frame(width: 34, height: 34)
                        .background(Circle().strokeBorder(Seal.line, style: StrokeStyle(lineWidth: 1.2, dash: [3, 3])))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .sealHelp("New group")
                .accessibilityLabel("New Group")
                .accessibilityIdentifier("group.new")
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.never)
        .onReceive(NotificationCenter.default.publisher(for: .macAuthPreviewScreen)) { note in
            if note.object as? String == "newGroup" { newGroup() }
        }
    }

    private func pill(_ title: String, _ value: SidebarSelection) -> some View {
        let isOn = selection == value
        return Button {
            selection = value
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isOn ? Seal.paper : Seal.ink)
                .padding(.horizontal, 15)
                .frame(height: 34)
                .background {
                    Capsule()
                        .fill(isOn ? Seal.ink : Seal.paper)
                        .shadow(color: Seal.shadow, radius: isOn ? 3 : 1.5, y: isOn ? 2 : 1)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func newGroup() {
        overlay.showDialog(SealDialog(
            title: "New Group",
            message: "Groups organize accounts. Deleting a group never deletes its accounts.",
            field: ("Name", ""),
            confirmTitle: "Create"
        ) { name in
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            Task {
                if let group = try? await model.vault.createGroup(named: name) { selection = .group(group.id) }
            }
            return true
        })
    }

    private func rename(_ group: AccountGroup) {
        overlay.showDialog(SealDialog(title: "Rename Group", field: ("Name", group.name), confirmTitle: "Rename") { name in
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            Task { try? await model.vault.renameGroup(group.id, to: name) }
            return true
        })
    }

    private func delete(_ group: AccountGroup) {
        overlay.showDialog(SealDialog(
            title: "Delete “\(group.name)”?",
            message: "Its accounts stay in MacAuth, under All.",
            confirmTitle: "Delete Group",
            isDestructive: true
        ) { _ in
            Task { try? await model.vault.deleteGroup(group.id) }
            if selection == .group(group.id) { selection = .all }
            return true
        })
    }
}

// MARK: - Toolbar

/// The floating wax toolbar: Scan, Add, Lock and More.
private struct StackToolbar: View {
    let windowID: UUID
    @Environment(AppModel.self) private var model
    @Environment(SealOverlayCenter.self) private var overlay
    @Environment(\.openWindow) private var openWindow
    @State private var addFrame: CGRect = .zero
    @State private var moreFrame: CGRect = .zero

    var body: some View {
        HStack(spacing: 6) {
            Button { model.beginScan(in: windowID) } label: {
                Image(systemName: "qrcode.viewfinder")
            }
            .buttonStyle(SealRoundButtonStyle(isProminent: true, diameter: 50))
            .disabled(model.capture.isBusy)
            .sealHelp("Scan a QR code shown in another window or on a display (⌥⌘S)")
            .accessibilityLabel("Scan from Screen")
            .accessibilityIdentifier("toolbar.scan")

            Button { showAddMenu() } label: { Image(systemName: "plus") }
                .buttonStyle(SealRoundButtonStyle(diameter: 50))
                .sealFrame($addFrame)
                .sealHelp("Add an account")
                .accessibilityLabel("Add")
                .accessibilityIdentifier("toolbar.add")

            Button { model.lock.lockNow() } label: { Image(systemName: "lock") }
                .buttonStyle(SealRoundButtonStyle(diameter: 50))
                .sealHelp("Lock MacAuth (⌘L)")
                .accessibilityLabel("Lock")
                .accessibilityIdentifier("toolbar.lock")

            Button { showMoreMenu() } label: { Image(systemName: "ellipsis") }
                .buttonStyle(SealRoundButtonStyle(diameter: 50))
                .sealFrame($moreFrame)
                .sealHelp("Settings, backups and more")
                .accessibilityLabel("More")
                .accessibilityIdentifier("toolbar.more")
        }
        .padding(7)
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(Seal.paper.opacity(0.72)))
                .overlay(Capsule().strokeBorder(Seal.line.opacity(0.7), lineWidth: 0.5))
                .shadow(color: Seal.shadowStrong, radius: 18, y: 10)
        }
        .padding(.bottom, 20)
        .onReceive(NotificationCenter.default.publisher(for: .macAuthPreviewScreen)) { note in
            switch note.object as? String {
            case "addMenu": showAddMenu()
            case "moreMenu": showMoreMenu()
            default: break
            }
        }
    }

    private func showAddMenu() {
        overlay.showMenu(at: addFrame, items: [
            .action("Enter Setup Key…", symbol: "keyboard", identifier: "menu.manual") { model.present(.manualEntry, in: windowID) },
            .action("Import QR Images…", symbol: "photo", identifier: "menu.import") { model.importQRImage(in: windowID) },
            .action("Paste QR or Setup Link", symbol: "doc.on.clipboard", identifier: "menu.paste") { model.pasteSetupCode(in: windowID) },
            .divider,
            .action("Restore from Backup…", symbol: "arrow.counterclockwise", identifier: "menu.restore") { model.chooseBackupToRestore(in: windowID) },
        ])
    }

    private func showMoreMenu() {
        overlay.showMenu(at: moreFrame, items: [
            .action("Settings…", symbol: "gearshape", identifier: "menu.settings") {
                openWindow(id: "settings")
            },
            .divider,
            .action("Export Encrypted Backup…", symbol: "lock.doc", enabled: !model.vault.isEmpty) {
                model.present(.exportBackup, in: windowID)
            },
            .action("Diagnostics…", symbol: "stethoscope") { model.present(.diagnostics, in: windowID) },
        ])
    }
}

/// Shown instead of the toolbar while several envelopes are selected.
private struct SelectionBar: View {
    let ids: Set<UUID>
    let done: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(SealOverlayCenter.self) private var overlay
    @State private var moveFrame: CGRect = .zero

    var body: some View {
        let accounts = ids.compactMap { model.vault.account($0) }
        let allFavorite = accounts.allSatisfy(\.isFavorite)
        HStack(spacing: 8) {
            Text("\(ids.count) selected")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Seal.ink)
                .padding(.leading, 10)
            Spacer(minLength: 4)
            Button { Task { try? await model.vault.setFavorite(ids, !allFavorite) } } label: {
                Image(systemName: allFavorite ? "star.slash" : "star")
            }
            .buttonStyle(SealRoundButtonStyle(diameter: 38))
            .sealHelp(allFavorite ? "Remove from Favorites" : "Add to Favorites")
            .accessibilityLabel(allFavorite ? "Remove from Favorites" : "Add to Favorites")
            Button { showMoveMenu() } label: { Image(systemName: "folder") }
                .buttonStyle(SealRoundButtonStyle(diameter: 38))
                .sealFrame($moveFrame)
                .sealHelp("Move to Group")
                .accessibilityLabel("Move to Group")
            Button { Task { await model.delete(ids) } } label: { Image(systemName: "trash") }
                .buttonStyle(SealRoundButtonStyle(diameter: 38))
                .sealHelp("Delete \(ids.count) accounts")
                .accessibilityLabel("Delete \(ids.count) Accounts")
            Button("Done", action: done)
                .buttonStyle(SealButtonStyle(kind: .wax, size: .small))
                .keyboardShortcut(.cancelAction)
        }
        .padding(7)
        .frame(width: Seal.windowWidth - 2 * Seal.gutter)
        .background {
            Capsule()
                .fill(Seal.paper)
                .shadow(color: Seal.shadowStrong, radius: 18, y: 10)
        }
        .padding(.bottom, 20)
    }

    private func showMoveMenu() {
        var items: [SealMenuItem] = [.action("No Group") { Task { try? await model.vault.move(ids, toGroup: nil) } }]
        if !model.vault.groups.isEmpty { items.append(.divider) }
        items += model.vault.groups.map { group in
            .action(group.name, symbol: "folder") { Task { try? await model.vault.move(ids, toGroup: group.id) } }
        }
        overlay.showMenu(at: moveFrame, items: items)
    }
}
