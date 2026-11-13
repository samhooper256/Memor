//
//  QuitGuard.swift
//  Memor
//
//  The app delegate's quit confirmation. Add Instance tabs are in-memory
//  drafts and the Edit Instance window has no autosave, so ⌘Q used to end
//  the process with them, silently. (2026-11-01: an accidental ⌘Q — aimed at
//  ⌘W to close the Search window — took an in-progress Person edit with it.
//  The unified log showed AppKit's performKeyEquivalent: → sendAction: →
//  terminate: and a clean exit 0, which looked exactly like a crash to the
//  user; a normal exit writes no crash report, so there was nothing in
//  DiagnosticReports.) Quitting now asks first while any Add tab is dirty or
//  the Edit Instance window is open — open, not modified. The editor does
//  track unsaved edits now, for its own close warning
//  (InstanceEditorWindowView.hasUnsavedEdits), but this half of the check
//  deliberately stays conservative: it is the last line of defense, and
//  "open" cannot have a false negative.
//

import AppKit

/// Whether the app window with this scene id (or, failing that, this title)
/// is open. A minimized window counts: it still holds its (possibly unsaved)
/// content.
func isAppWindowOpen(id: String, title: String) -> Bool {
    NSApp.windows.contains { window in
        (window.isVisible || window.isMiniaturized)
            && (window.identifier?.rawValue == id || window.title == title)
    }
}

final class MemorAppDelegate: NSObject, NSApplicationDelegate {
    /// The Add Instance window's tabs; MemorApp sets it at launch.
    weak var addInstanceWindowState: AddInstanceWindowState?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let dirtyTabCount = addInstanceWindowState?.drafts.filter(\.isDirty).count ?? 0
        let isEditWindowOpen = isAppWindowOpen(id: "edit-instance", title: "Edit Instance")
        guard dirtyTabCount > 0 || isEditWindowOpen else { return .terminateNow }

        var reasons: [String] = []
        if dirtyTabCount > 0 {
            reasons.append(dirtyTabCount == 1
                ? "an Add Instance tab has unsaved content"
                : "\(dirtyTabCount) Add Instance tabs have unsaved content")
        }
        if isEditWindowOpen {
            reasons.append("the Edit Instance window is open")
        }
        let summary = reasons.joined(separator: ", and ")

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit with unsaved work?"
        alert.informativeText = summary.prefix(1).uppercased() + String(summary.dropFirst())
            + ". Anything not saved will be lost."
        // Return cancels (the safe choice for an accidental ⌘Q); NSAlert also
        // maps Escape to a button titled "Cancel".
        alert.addButton(withTitle: "Cancel")
        let quitButton = alert.addButton(withTitle: "Quit Anyway")
        quitButton.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}
