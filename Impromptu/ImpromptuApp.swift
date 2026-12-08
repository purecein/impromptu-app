import SwiftUI

// MARK: - AppDelegate

/// LSUIElement(메뉴바 전용) 앱은 applicationIconImage를 자동 세팅하지 않음.
/// applicationDidFinishLaunching 시점에 명시적으로 지정해 NSAlert 계열
/// 다이얼로그(confirmationDialog 등)에 올바른 앱 아이콘이 표시되도록 한다.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let url  = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
    }
}

// MARK: - App

@main
struct ImpromptuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var services = AppServices()
    @State private var settingsNavigation = SettingsNavigation()

    var body: some Scene {
        MenuBarExtra {
            AppMenu()
                .environmentObject(services.midiManager)
                .environmentObject(services.recordingStore)
                .environmentObject(services.settings)
                .environment(services.templateManager)
        } label: {
            let status = SessionStatus(state: services.recordingStore.session.state)
            Image(systemName: status.symbol)
                .foregroundStyle(status == .recording ? .red : .primary)
                .accessibilityLabel(Text(status.title))
        }
        .menuBarExtraStyle(.menu)

        studioScene

        Window("app.window.settings", id: "settings") {
            SettingsView()
                .environmentObject(services.midiManager)
                .environmentObject(services.audioEngine)
                .environmentObject(services.settings)
                .environmentObject(services.sfDownloader)
                .environment(services.templateManager)
                .environment(settingsNavigation)
        }
        .defaultSize(width: 650, height: 450)
    }

    private var studioScene: some Scene {
        // Install from App's environment even when the studio and menu are closed.
        let open = openWindow
        services.recordingStore.onStudioPresentationRequested = {
            NSApp.activate(ignoringOtherApps: true)
            open(id: "studio")
        }

        return Window("app.window.studio", id: "studio") {
            StudioView()
                .environmentObject(services.midiManager)
                .environmentObject(services.recordingStore)
                .environmentObject(services.midiPlayer)
                .environmentObject(services.settings)
                .environment(services.templateManager)
                .environment(settingsNavigation)
        }
        .defaultSize(width: 480, height: 580)
        .windowResizability(.contentSize)
    }
}
