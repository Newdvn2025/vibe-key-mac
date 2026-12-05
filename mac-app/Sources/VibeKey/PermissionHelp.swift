import AppKit
import UniformTypeIdentifiers

/// Navigation and a file drag source only. Never edits the system authorization store.
enum PermissionHelp {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    static var applicationURL: URL { Bundle.main.bundleURL }
    static func openSettings() { NSWorkspace.shared.open(settingsURL) }
    static func revealApplication() { NSWorkspace.shared.activateFileViewerSelecting([applicationURL]) }
    static func dragProvider(url: URL = applicationURL) -> NSItemProvider {
        let provider = NSItemProvider(object: url as NSURL)
        provider.suggestedName = url.lastPathComponent
        return provider
    }
    static func restart(coordinator: Coordinator) {
        guard coordinator.phase == .idle else { return }
        coordinator.shutdown()
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Positional arguments keep app paths out of shell code; the lease is CLOEXEC.
        helper.arguments = ["-c", "i=0; while kill -0 \"$1\" 2>/dev/null; do i=$((i+1)); [ \"$i\" -ge 50 ] && exit 75; sleep 0.1; done; exec /usr/bin/open -n \"$2\"", "vibekey-restart", String(ProcessInfo.processInfo.processIdentifier), applicationURL.path]
        helper.standardOutput = FileHandle.nullDevice; helper.standardError = FileHandle.nullDevice
        do { try helper.run(); NSApp.terminate(nil) }
        catch { NSWorkspace.shared.open(applicationURL) }
    }
}
