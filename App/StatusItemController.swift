import AppKit
import SwiftUI
import Observation
import CloudflareKit

@MainActor
final class StatusItemController: NSObject {
    private let state: AppState
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let onSettings: () -> Void

    init(state: AppState, onSettings: @escaping () -> Void) {
        self.state = state
        self.onSettings = onSettings
        super.init()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: PopoverView(state: state, onQuit: { NSApp.terminate(nil) }, onSettings: { [weak self] in self?.openSettings() }))
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
        }
        render()
    }

    /// Re-renders whenever AppState changes (Observation tracks only what render() reads).
    private func render() {
        withObservationTracking {
            let summary = state.summary
            let image = NSImage(systemSymbolName: summary.state.symbolName, accessibilityDescription: "Cloudflare status")
            image?.isTemplate = true
            statusItem.button?.image = image
            statusItem.button?.title = summary.title.isEmpty ? "" : " " + summary.title
            statusItem.button?.imagePosition = summary.title.isEmpty ? .imageOnly : .imageLeading
        } onChange: { [weak self] in
            Task { @MainActor in self?.render() }
        }
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "Settings…", action: #selector(openSettingsAction), keyEquivalent: ",").target = self
            menu.addItem(withTitle: "Reload", action: #selector(reload), keyEquivalent: "r").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q").target = self
            statusItem.menu = menu
            sender.performClick(nil)
            statusItem.menu = nil
        } else if popover.isShown {
            popover.performClose(nil)
        } else {
            Task { await state.reload(force: true) }
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func openSettings() { popover.performClose(nil); onSettings() }
    @objc private func openSettingsAction() { openSettings() }
    @objc private func reload() { Task { await state.reload(force: true) } }
    @objc private func quit() { NSApp.terminate(nil) }
}
