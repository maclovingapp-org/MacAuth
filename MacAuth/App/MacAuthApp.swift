import AppKit
import MaclovingKit
import MaclovingOnboarding
import SwiftUI

@main
struct MacAuthApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        Seal.registerFonts()
        let model = AppModel.make()
        _model = State(initialValue: model)
        AppDelegate.model = model
    }

    var body: some Scene {
        WindowGroup("MacAuth", id: "main") {
            MainWindowRoot()
                .environment(model)
                .preferredColorScheme(preferredScheme)
        }
        .defaultSize(width: Seal.windowWidth, height: 780)
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(LaunchConfiguration.isHostingUnitTests ? .suppressed : .automatic)
        .commands {
            MaclovingAboutCommand()
            MacAuthCommands(model: model)
        }

        // MacAuth's own Settings window, so it can be drawn in paper and wax
        // instead of the standard Settings chrome.
        Window("MacAuth Settings", id: "settings") {
            SettingsView()
                .environment(model)
                .preferredColorScheme(preferredScheme)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 610, height: 680)

        MenuBarExtra(isInserted: menuBarBinding) {
            MenuBarContent()
                .environment(model)
                .preferredColorScheme(preferredScheme)
        } label: {
            if model.lock.isLocked {
                Label("MacAuth", systemImage: "lock.shield")
            } else {
                // The wax-seal glyph from the app icon, as a template image.
                Label("MacAuth", image: "MenuBarIcon")
            }
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.showMenuBarExtra },
            set: { model.preferences.showMenuBarExtra = $0 }
        )
    }

    /// UI tests can force an appearance; otherwise the Appearance setting decides.
    private var preferredScheme: ColorScheme? {
        switch model.configuration.appearance {
        case "dark": return .dark
        case "light": return .light
        default: break
        }
        switch model.preferences.appearance {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

/// Starts update checks once launch has finished; finishes pending deletions
/// and clears an owned clipboard code on quit.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let model = Self.model, !LaunchConfiguration.isHostingUnitTests else { return }
        // Owner review: `-MacAuthOnboardingSnapshots <dir>` writes every onboarding page, then quits.
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-MacAuthOnboardingSnapshots"), arguments.indices.contains(index + 1) {
            _ = try? MacAuthOnboarding.writeSnapshots(model: model, to: URL(fileURLWithPath: arguments[index + 1]))
            NSApp.terminate(nil)
            return
        }
        // Only now: by this point macOS has opened the main window.
        model.updates.start()
        MacAuthOnboarding.showIfNeeded(model: model)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = Self.model else { return .terminateNow }
        Task { @MainActor in
            await model.prepareForTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running when the menu bar extra is enabled.
        !(Self.model?.preferences.showMenuBarExtra ?? false)
    }
}
