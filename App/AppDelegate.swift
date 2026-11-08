import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let state = AppState()
    private var statusController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusController = StatusItemController(state: state)
        state.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        state.stop()
    }
}
