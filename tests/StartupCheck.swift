import AppKit

// Only the copy in the disposable directory is started and stopped.
// Never click Unlock or interact with a user's existing windows.
@main struct StartupCheck {
    @MainActor static func main() throws {
        let executable = URL(fileURLWithPath: CommandLine.arguments[1])
        let scratch = URL(fileURLWithPath: CommandLine.arguments[2])
        guard executable.path.hasPrefix(scratch.path + "/"), scratch.lastPathComponent.hasPrefix("keyfold-startup.") else {
            throw NSError(domain: "Isolated app copy required", code: 1)
        }
        let previous = NSWorkspace.shared.frontmostApplication
        let child = Process()
        child.executableURL = executable
        child.environment = ["HOME": scratch.path, "GNUPGHOME": scratch.appendingPathComponent("test-home").path,
                             "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        child.standardInput = FileHandle.nullDevice
        try child.run()
        defer {
            if child.isRunning { child.terminate(); child.waitUntilExit() }
            previous?.activate()
        }
        let end = Date().addingTimeInterval(10)
        while child.isRunning && Date() < end {
            if let windowApp = NSRunningApplication(processIdentifier: child.processIdentifier),
               windowApp.isFinishedLaunching {
                RunLoop.current.run(until: Date().addingTimeInterval(0.45))
                guard child.isRunning else { break }
                print("PASS  Signed, isolated release finished launching with its startup guards enabled")
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        throw NSError(domain: "Startup failed", code: 1)
    }
}
