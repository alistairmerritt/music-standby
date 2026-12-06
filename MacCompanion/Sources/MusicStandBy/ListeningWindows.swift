import AppKit
import CompanionCore
import SwiftUI

/// The Listening and Listening History windows (6 December 2026), opened
/// from the gear menu. Plain AppKit windows rather than SwiftUI scenes, so
/// neither can open by itself at launch; each is let go when it closes, so a
/// closed window does no work.
@MainActor
final class ListeningWindows: NSObject, NSWindowDelegate {
    let controller: ListeningController
    private var settings: NSWindow?
    private var history: NSWindow?

    init(controller: ListeningController) {
        self.controller = controller
    }

    func showSettings() {
        settings = show(settings, title: "Listening Settings", autosave: "Listening", resizable: false) { [unowned self] in
            AnyView(ListeningSettingsWindow(controller: controller, showHistory: { [weak self] in self?.showHistory() }))
        }
    }

    func showHistory() {
        history = show(history, title: "Listening History", autosave: "ListeningHistory", resizable: true) { [unowned self] in
            AnyView(ListeningHistoryWindow(controller: controller, showSettings: { [weak self] in self?.showSettings() }))
        }
    }

    private func show(_ existing: NSWindow?, title: String, autosave: String, resizable: Bool,
                      content: () -> AnyView) -> NSWindow {
        let window = existing ?? makeWindow(title: title, autosave: autosave, resizable: resizable, content: content())
        // A menu bar app isn't frontmost when its menu is used.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func makeWindow(title: String, autosave: String, resizable: Bool, content: AnyView) -> NSWindow {
        let host = NSHostingController(rootView: content)
        // The window follows the content: settings grow as sections open.
        if !resizable { host.sizingOptions = [.preferredContentSize] }
        let window = NSWindow(contentViewController: host)
        window.title = title
        window.styleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName(autosave)
        window.delegate = self
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow else { return }
        if closed === settings { settings = nil }
        if closed === history { history = nil }
        closed.contentViewController = nil
    }
}
