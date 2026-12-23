import AppKit
import MacAuthCore
import SwiftUI
import UniformTypeIdentifiers

/// The stack of envelopes for the current filter and search, or the right empty state.
struct AccountStack: View {
    let windowID: UUID
    let filter: SidebarSelection
    let query: String
    @Binding var selection: Set<UUID>
    @Binding var letter: LetterRequest?
    @Environment(AppModel.self) private var model
    @FocusState private var stackFocused: Bool

    var body: some View {
        let vault = model.vault
        let accounts = vault.accounts(in: filter, matching: query)
        Group {
            switch vault.phase {
            case .loading:
                StackMessage(mark: .keyhole, title: "Opening your accounts…", spinner: true)
            case let .failed(message):
                StackMessage(mark: .symbol("exclamationmark"), title: "MacAuth couldn’t open its account list",
                             detail: "\(message) Your secrets remain in the Keychain.") {
                    Button("Try Again") { Task { await model.vault.load() } }
                        .buttonStyle(SealButtonStyle(kind: .wax))
                }
            case .ready:
                if vault.isEmpty {
                    EmptyStateView(windowID: windowID)
                } else if accounts.isEmpty {
                    emptyFilter
                } else {
                    stack(accounts)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            model.handleDroppedFiles(urls, in: windowID)
            return true
        }
    }

    @ViewBuilder
    private var emptyFilter: some View {
        if !query.isEmpty {
            StackMessage(mark: .symbol("magnifyingglass"), title: "No Results for “\(query)”",
                         detail: "Check the spelling, or search for the service or the account name.")
        } else {
            switch filter {
            case .favorites:
                StackMessage(mark: .symbol("star"), title: "No Favorites",
                             detail: "Open an envelope and press the star to keep it here and in the menu bar.")
            case .recentlyAdded:
                StackMessage(mark: .symbol("clock"), title: "Nothing Added Recently",
                             detail: "Accounts added in the last two weeks appear here.")
            default:
                StackMessage(mark: .symbol("folder"), title: "No Accounts in This Group",
                             detail: "Open an envelope and choose this group, or select several and use Move to Group.")
            }
        }
    }

    private func stack(_ accounts: [AccountMetadata]) -> some View {
        let canReorder = filter.supportsReordering && query.isEmpty
        return ScrollViewReader { proxy in
            ScrollView {
                BannerStack()
                    .padding(.horizontal, Seal.gutter)
                    // Clear of the header's fade while the list is at the top.
                    .padding(.top, 18)
                LazyVStack(spacing: -Seal.cardOverlap) {
                    ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                        EnvelopeCard(
                            account: account,
                            isSelected: selection.contains(account.id),
                            onOpen: { modifiers in open(account, modifiers: modifiers, in: accounts) }
                        )
                        .zIndex(Double(index))
                        .id(account.id)
                        .modifier(ReorderModifier(enabled: canReorder, account: account, accounts: accounts))
                        .sealContextMenu { AccountMenu.items(for: menuTargets(account), model: model, windowID: windowID) { letter = LetterRequest(id: account.id) } }
                    }
                }
                .padding(.horizontal, Seal.gutter)
                .padding(.top, 6)
                .padding(.bottom, 110)
            }
            .scrollIndicators(.never)
            .focusable()
            .focusEffectDisabled()
            .focused($stackFocused)
            .onMoveCommand { direction in
                moveSelection(direction, in: accounts, proxy: proxy)
            }
            .onKeyPress(.return) {
                guard selection.count == 1, let id = selection.first else { return .ignored }
                copy(id)
                return .handled
            }
            .onKeyPress(.space) {
                guard selection.count == 1, let id = selection.first else { return .ignored }
                letter = LetterRequest(id: id)
                return .handled
            }
            .onDeleteCommand {
                let ids = selection
                Task { await model.delete(ids) }
            }
            .onCopyCommand {
                guard selection.count == 1, let id = selection.first,
                      let code = model.codes.code(for: id) ?? model.codes.hotpCodes[id]?.code else { return [] }
                Task { @MainActor in
                    // Let SwiftUI finish writing, then adopt it for timed clearing.
                    try? await Task.sleep(for: .milliseconds(150))
                    model.adoptSystemCopy(of: code)
                    model.toasts.success("Copied", systemImage: "doc.on.doc.fill")
                    model.vault.markUsed(id)
                }
                return [NSItemProvider(object: code as NSString)]
            }
            .accessibilityIdentifier("codeList")
            .task {
                // UI testing only: start scrolled, to review the header's fade.
                guard model.configuration.previewScreen == "scrolled", accounts.count > 2 else { return }
                try? await Task.sleep(for: .milliseconds(800))
                proxy.scrollTo(accounts[1].id, anchor: .top)
            }
        }
    }

    private func menuTargets(_ account: AccountMetadata) -> Set<UUID> {
        selection.contains(account.id) && selection.count > 1 ? selection : [account.id]
    }

    private func open(_ account: AccountMetadata, modifiers: EventModifiers, in accounts: [AccountMetadata]) {
        stackFocused = true
        if modifiers.contains(.command) {
            if selection.contains(account.id) { selection.remove(account.id) } else { selection.insert(account.id) }
            return
        }
        if modifiers.contains(.shift), let anchor = selection.first,
           let from = accounts.firstIndex(where: { $0.id == anchor }),
           let to = accounts.firstIndex(where: { $0.id == account.id }) {
            selection = Set(accounts[min(from, to)...max(from, to)].map(\.id))
            return
        }
        selection = [account.id]
        letter = LetterRequest(id: account.id)
    }

    private func moveSelection(_ direction: MoveCommandDirection, in accounts: [AccountMetadata], proxy: ScrollViewProxy) {
        guard !accounts.isEmpty else { return }
        let current = selection.count == 1 ? accounts.firstIndex { $0.id == selection.first } : nil
        let next: Int
        switch direction {
        case .down: next = min((current ?? -1) + 1, accounts.count - 1)
        case .up: next = max((current ?? accounts.count) - 1, 0)
        default: return
        }
        selection = [accounts[next].id]
        proxy.scrollTo(accounts[next].id)
    }

    private func copy(_ id: UUID) {
        Task {
            if model.vault.account(id)?.parameters.type == .hotp, model.codes.hotpCodes[id] == nil {
                await model.generateHOTP(for: id, copy: true)
            } else {
                await model.copyCode(for: id)
            }
        }
    }
}

/// Drag an envelope onto another to move it there.
private struct ReorderModifier: ViewModifier {
    let enabled: Bool
    let account: AccountMetadata
    let accounts: [AccountMetadata]
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        if enabled {
            content
                .draggable(account.id.uuidString) {
                    AccountSeal(name: account.displayIssuer, size: 56)
                }
                .dropDestination(for: String.self) { items, _ in
                    guard let raw = items.first, let moving = UUID(uuidString: raw), moving != account.id,
                          let from = accounts.firstIndex(where: { $0.id == moving }),
                          let to = accounts.firstIndex(where: { $0.id == account.id }) else { return false }
                    let vault = model.vault
                    let visible = accounts
                    Task { try? await vault.reorder(visible: visible, from: IndexSet(integer: from), to: to > from ? to + 1 : to) }
                    return true
                }
        } else {
            content
        }
    }
}

/// The actions for one or more accounts, used by right-click and the letter.
enum AccountMenu {
    @MainActor
    static func items(for ids: Set<UUID>, model: AppModel, windowID: UUID, openLetter: @escaping () -> Void) -> [SealMenuItem] {
        let accounts = ids.compactMap { model.vault.account($0) }
        var items: [SealMenuItem] = []
        if accounts.count == 1, let account = accounts.first {
            if account.parameters.type == .hotp {
                items.append(.action("Generate Next Code", symbol: "arrow.clockwise") {
                    Task { await model.generateHOTP(for: account.id, copy: false) }
                })
                items.append(.action("Copy & Advance Counter", symbol: "doc.on.doc") {
                    Task { await model.generateHOTP(for: account.id, copy: true) }
                })
            } else {
                items.append(.action("Copy Code", symbol: "doc.on.doc") { Task { await model.copyCode(for: account.id) } })
            }
            items.append(.action("Open", symbol: "envelope.open", perform: openLetter))
            items.append(.divider)
        }
        guard !accounts.isEmpty else { return items }
        let allFavorite = accounts.allSatisfy(\.isFavorite)
        items.append(.action(allFavorite ? "Remove from Favorites" : "Add to Favorites", symbol: allFavorite ? "star.slash" : "star") {
            Task { try? await model.vault.setFavorite(ids, !allFavorite) }
        })
        items.append(.header("Move to Group"))
        let shared = Set(accounts.map(\.groupID)).count == 1 ? accounts.first?.groupID : UUID?.some(UUID())
        items.append(.action("No Group", symbol: shared == UUID?.none ? "checkmark" : "tray") { Task { try? await model.vault.move(ids, toGroup: nil) } })
        for group in model.vault.groups {
            items.append(.action(group.name, symbol: shared == group.id ? "checkmark" : "folder") { Task { try? await model.vault.move(ids, toGroup: group.id) } })
        }
        items.append(.divider)
        items.append(.action(accounts.count == 1 ? "Delete Account" : "Delete \(accounts.count) Accounts…", symbol: "trash", destructive: true) {
            Task { await model.delete(ids) }
        })
        return items
    }
}

/// A centred seal, a serif title and a line of help, for loading and empty lists.
struct StackMessage<Actions: View>: View {
    var mark: SealMark
    var title: String
    var detail: String?
    var spinner = false
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            WaxSeal(mark: mark, size: 72)
            Text(title)
                .font(Seal.serif(26, relativeTo: .title2))
                .foregroundStyle(Seal.ink)
                .multilineTextAlignment(.center)
            if let detail {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Seal.ink2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if spinner { SealSpinner() }
            actions
        }
        .padding(.horizontal, 40)
        .padding(.bottom, 90)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

extension StackMessage where Actions == EmptyView {
    init(mark: SealMark, title: String, detail: String? = nil, spinner: Bool = false) {
        self.init(mark: mark, title: title, detail: detail, spinner: spinner) { EmptyView() }
    }
}
