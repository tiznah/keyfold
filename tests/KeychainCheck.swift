import Foundation

// Static regression check only. Never perform even a test Keychain query.
@main
struct KeychainCheck {
    static func main() throws {
        let args = CommandLine.arguments
        let symbols = try String(contentsOfFile: args[1], encoding: .utf8)
        let mutation = #"\b_?(SecItem(Add|Delete|Update)|SecKeychain[A-Za-z0-9]*|SecKey(CreateRandomKey|GeneratePair|GeneratePairAsync)|SecPKCS12Import)\b"#
        func check(_ passed: Bool, _ message: String) {
            guard passed else {
                FileHandle.standardError.write(Data(("FAIL  " + message + "\n").utf8))
                exit(1)
            }
        }
        check(symbols.contains("_SecItemCopyMatching"), "Missing legacy read in the storage module")
        check(symbols.range(of: mutation, options: .regularExpression) == nil, "Storage imports a Keychain writer")
        print("PASS  Release storage imports the legacy reader and no direct Keychain writers")
        var reads = 0
        for file in args.dropFirst(2) {
            let source = try String(contentsOfFile: file, encoding: .utf8)
            check(source.range(of: mutation, options: .regularExpression) == nil &&
                  !source.contains("/usr/bin/security"), "Review possible Keychain mutation in " + file)
            let calls = source.components(separatedBy: "SecItemCopyMatching").count - 1
            if calls > 0 {
                check(file == "Sources/History.swift", "Unexpected Keychain reader in " + file)
                let legacy = source.components(separatedBy: "enum LegacyHistory {").last?
                    .components(separatedBy: "\n}").first ?? ""
                check(legacy.contains("SecItemCopyMatching") && legacy.contains("kSecAttrSynchronizable as String: false"),
                      "Expected only local, non-synchronizing migration reads")
                reads += calls
            }
        }
        check(reads == 1, "Review unexpected number of Keychain queries")
        print("PASS  Only the legacy migration reads Keychain in app source")
    }
}
