import AppKit
import SwiftUI

@main
struct SpliceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        Window("Splice", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 760, minHeight: 480)
        }
        .commands {
            AppCommands(model: model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Files dropped on the Dock icon or opened via Finder land here.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        AppModel.shared.open(url: url)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

struct AppCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open…") { model.presentOpenPanel() }
                .keyboardShortcut("o", modifiers: .command)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Export…") { model.beginExport() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(model.doc == nil)
            Button("Save Audio Only…") { model.quickSaveAudio() }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(model.doc?.hasAudio != true)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { model.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.canUndo)
            Button("Redo") { model.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo)
        }
        CommandMenu("Clip") {
            Button("Set In Point at Playhead") { model.setMarkIn() }
                .disabled(model.doc == nil)
            Button("Set Out Point at Playhead") { model.setMarkOut() }
                .disabled(model.doc == nil)
            Button("Clear In/Out") { model.clearMarks() }
                .disabled(model.markIn == nil && model.markOut == nil)
            Divider()
            Button("Trim to Selection") { model.trimToSelection() }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(model.selectionRange == nil)
            Button("Cut Selection Out") { model.cutSelection() }
                .disabled(model.selectionRange == nil)
            Divider()
            Button("Split at Playhead") { model.splitAtPlayhead() }
                .disabled(model.doc == nil)
            Button("Delete Selected Segment") { model.deleteSelectedSegment() }
                .disabled(model.selectedSegmentID == nil)
        }
    }
}
