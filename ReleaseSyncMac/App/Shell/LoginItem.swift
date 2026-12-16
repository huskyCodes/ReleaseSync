import AppKit
import Observation
import ServiceManagement

/// Opening ReleaseSync when the person logs in. macOS keeps the truth (it can be changed in System Settings too), so it is asked, never remembered.
@MainActor
@Observable
final class LoginItem {
    enum State { case off, on, needsApproval }
    /// What macOS does, so tests can stand in for it.
    struct Service: Sendable {
        var status: @Sendable () -> SMAppService.Status = { SMAppService.mainApp.status }
        var register: @Sendable () throws -> Void = { try SMAppService.mainApp.register() }
        var unregister: @Sendable () throws -> Void = { try SMAppService.mainApp.unregister() }
    }

    private(set) var state = State.off
    private(set) var problem: String?
    private let service: Service

    init(service: Service = Service()) { self.service = service }

    func refresh() async {
        let status = await Task.detached { [service] in service.status() }.value
        state = status == .enabled ? .on : (status == .requiresApproval ? .needsApproval : .off)
    }

    func set(_ on: Bool) async {
        problem = nil
        let failure: String? = await Task.detached { [service] in
            do { if on { try service.register() } else if service.status() != .notRegistered, service.status() != .notFound { try service.unregister() }; return nil } catch { return error.localizedDescription }
        }.value
        await refresh()
        // waiting for approval is reported as an error too, but the state already says so
        if let failure, state != .needsApproval { problem = "macOS wouldn't change that: " + failure }
    }

    static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// macOS opened ReleaseSync at login, rather than the person.
    static func openedAtLogin(_ event: NSAppleEventDescriptor? = NSAppleEventManager.shared().currentAppleEvent) -> Bool {
        event?.eventID == AEEventID(kAEOpenApplication) && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }
}
