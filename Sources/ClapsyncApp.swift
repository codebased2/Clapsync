import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in Demo.runIfRequested() }
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in AppState.shared.add(urls) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct ClapsyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        WindowGroup("Clapsync") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 820, minHeight: 440)
        }
        .defaultSize(width: 1180, height: 620)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Media…") { state.openPanel() }.keyboardShortcut("o")
                Button("Clear All") { state.clear() }.keyboardShortcut(.delete, modifiers: [.command, .shift])
            }
            CommandMenu("Sync") {
                Button("Sync") { state.sync() }.keyboardShortcut("r").disabled(state.busy || state.media.count < 2)
                Button("Cancel") { state.cancel() }.keyboardShortcut(".").disabled(!state.busy)
                Divider()
                Button("Export Premiere XML…") { state.showExportSheet = true }
                    .keyboardShortcut("e").disabled(state.busy || (state.result?.groups.isEmpty ?? true))
            }
        }
    }
}
