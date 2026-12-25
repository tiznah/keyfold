import Foundation

@main struct LegacyAgentCheck {
    static func main() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        guard url.path.hasPrefix("/private/tmp/keyfold-legacy."), url.path == ProcessInfo.processInfo.environment["GNUPGHOME"] else {
            throw AppIssue("This test requires an isolated temporary home")
        }
        let gpg = GPG(home: url)
        guard let first = gpg.activeAgentVersion(), first.hasPrefix("2.2.") else { throw AppIssue("Requires a test 2.2 agent") }
        let data = try String(contentsOf: url.appendingPathComponent("message.asc"), encoding: .utf8)
        guard let original = try gpg.identities().first else { throw AppIssue("Test key missing") }
        print("PASS  Recognized a running old agent in the temporary home")
        do {
            _ = try gpg.restartLegacyAgent(confirmedVersion: "2.2.0")
            throw AppIssue("Unexpected restart")
        } catch let issue as AppIssue where issue.message.contains("changed") {}
        guard gpg.activeAgentVersion() == first else { throw AppIssue("An unconfirmed restart changed agents.") }
        print("PASS  Stale version confirmation has no effect")
        if first == "2.2.41" {
            do {
                _ = try gpg.decrypt(message: data)
                throw AppIssue("Expected a version conflict on the test image.")
            } catch let issue as AppIssue where issue.message.contains("older GPG agent") {}
            guard gpg.activeAgentVersion() == first else { throw AppIssue("Decryption restarted the temporary agent.") }
            print("PASS  A conflict explains recovery without switching automatically")
        }
        let next = try gpg.restartLegacyAgent(confirmedVersion: first)
        guard try next == gpg.version(), try gpg.identities().first?.fingerprint == original.fingerprint,
              try gpg.decrypt(message: data) == "Disposable test" else { throw AppIssue("Decryption after restart failed") }
        print("PASS  Matching confirmation starts bundled agent and decrypts with the same disposable key")
        do {
            _ = try gpg.restartLegacyAgent(confirmedVersion: next)
            throw AppIssue("Unexpected restart")
        } catch let issue as AppIssue where issue.message.contains("changed") {}
        print("PASS  Current GPG agent cannot be restarted from this compatibility action")
    }
}
