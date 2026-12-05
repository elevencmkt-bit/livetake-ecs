import AppKit
import LiveTakeUI
import SwiftUI

@main
struct LiveTakeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var library = ProjectLibrary()

    var body: some Scene {
        WindowGroup("LiveTake") {
            RootView(library: library)
                .frame(minWidth: 1180, minHeight: 780)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appInfo) {
                Button("About LiveTake") {
                    NSApp.orderFrontStandardAboutPanel(options: [
                        .applicationName: "LiveTake ECS",
                        .applicationVersion: LiveTakeVersion.string,
                    ])
                }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
