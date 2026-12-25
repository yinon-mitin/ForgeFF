import Foundation

@MainActor
final class AppCommandHandler: ObservableObject {
    var onAddFiles: () -> Void = {}
    var onAddFolder: () -> Void = {}
    var onStartOrResume: () -> Void = {}
    var onToggleStartPause: () -> Void = {}
    var onCancelQueue: () -> Void = {}
    var onRemoveSelected: () -> Void = {}
    var onCopySelected: () -> Void = {}
    var onPasteFiles: () -> Void = {}
    var onCutCompletedOutput: () -> Void = {}
    var onClearQueue: () -> Void = {}
    var onClearCompleted: () -> Void = {}
    var onToggleMoreSettings: () -> Void = {}
    var onShowAbout: () -> Void = {}

    func triggerAddFiles() { onAddFiles() }
    func triggerAddFolder() { onAddFolder() }
    func triggerStartOrResume() { onStartOrResume() }
    func triggerToggleStartPause() { onToggleStartPause() }
    func triggerCancelQueue() { onCancelQueue() }
    func triggerRemoveSelected() { onRemoveSelected() }
    func triggerCopySelected() { onCopySelected() }
    func triggerPasteFiles() { onPasteFiles() }
    func triggerCutCompletedOutput() { onCutCompletedOutput() }
    func triggerClearQueue() { onClearQueue() }
    func triggerClearCompleted() { onClearCompleted() }
    func triggerToggleMoreSettings() { onToggleMoreSettings() }
    func triggerShowAbout() { onShowAbout() }
}
