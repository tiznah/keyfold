import Foundation

@main struct EngineCheck {
    static func main() {
        let url = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard EngineIntegrity.validate(url) else {
            print("FAIL  Local GPG runtime failed its integrity checks.")
            exit(1)
        }
        print("PASS  Local GPG runtime matches all pinned resources.")
    }
}
