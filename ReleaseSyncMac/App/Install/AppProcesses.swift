import AppKit
import Darwin

/// Which programs are running from inside an app, and asking them to quit. Tests use their own.
protocol AppProcesses: Sendable {
    func running(in app: URL, bundleId: String?) async -> [Int32]
    /// Asks politely, the way choosing Quit does: the app may still ask about unsaved work, or refuse.
    func askToQuit(_ ids: [Int32]) async
}

struct SystemProcesses: AppProcesses {
    /// Everything whose program file is inside the app, so helpers and apps without a bundle identifier are found too. The identifier alone isn't
    /// enough: it is only a name the app gives itself, and a download could use another app's to get that one closed.
    func running(in app: URL, bundleId: String?) async -> [Int32] {
        // the real path, the way the system names it (Foundation leaves out "/private")
        guard let real = realpath(app.path, nil) else { return [] }
        defer { free(real) }
        let inside = String(cString: real) + "/"
        var ids = [pid_t](repeating: 0, count: max(Int(proc_listallpids(nil, 0)), 0) + 64)
        let count = proc_listallpids(&ids, Int32(ids.count * MemoryLayout<pid_t>.size))
        var found: [Int32] = []
        var buffer = [CChar](repeating: 0, count: 4096)
        for id in ids.prefix(max(Int(count), 0)) where id > 0 && id != getpid() {
            guard proc_pidpath(id, &buffer, UInt32(buffer.count)) > 0 else { continue }
            if String(cString: buffer).hasPrefix(inside) { found.append(id) }
        }
        // macOS may run a downloaded app from a hidden copy of itself ("translocated"), where the path says nothing
        if let bundleId {
            found += await MainActor.run {
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
                    .filter { $0.bundleURL?.path.contains("/AppTranslocation/") == true && $0.bundleURL?.lastPathComponent == app.lastPathComponent }.map(\.processIdentifier)
            }
        }
        return Array(Set(found))
    }

    func askToQuit(_ ids: [Int32]) async {
        await MainActor.run {
            let apps = ids.compactMap { NSRunningApplication(processIdentifier: $0) }.filter { $0.activationPolicy != .prohibited }
            if apps.isEmpty { for id in ids { kill(id, SIGTERM) } }      // only background helpers are left, which have no Quit to choose
            else { for app in apps { _ = app.terminate() } }
        }
    }
}
