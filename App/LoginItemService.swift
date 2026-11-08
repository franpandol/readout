import Foundation
import ServiceManagement

/// Launch at login through SMAppService (macOS 13+).
@MainActor
struct LoginItemService {
    enum State: Equatable { case enabled, disabled, needsApproval, unavailable }

    var state: State {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .needsApproval
        case .notRegistered: .disabled
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    func setEnabled(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}
