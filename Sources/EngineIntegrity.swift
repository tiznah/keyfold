import CryptoKit
import Foundation

// Pin the final, relocated helper executables, libraries and Pinentry resources.
// Upstream bottle hashes are different and recorded separately in bottles.json.
// This check assumes the app executable itself came from a trusted copy.
enum EngineIntegrity {
    private static let files = [
        "agent-launcher": "66d4c64b9dd02d593545bd1c3906e675d7cc9057e62ddb51ed6671f2ded00cf5",
        "gpg": "02b9a376fa5e1020639361269d1cd720d9d1e608021e5c8fac2bf7d720d6e4f9",
        "gpg-agent": "0075e61934e99802787f70f31d6b6ce3be703e3f0b87d34f72ca6631bef6c9ec",
        "gpg-connect-agent": "1dc3936826d2f6928b0b1817ff9825a20aa1d80185ec7d363e60b37ff4983bdd",
        "gpgconf": "c60d105d0538216461e2127431fec4cf01b694f52c7657a8ae44e23b0dfa26e1",
        "keyboxd": "7e02c5c93f412146bd2276adf338f048e2288a19a7661bd12b8c7bef295a78e9",
        "lib/libassuan.9.dylib": "ebd9c0bf83c4e14b6026df31389351551340994da49d3f3fd5b4d11d40ed347e",
        "lib/libgcrypt.20.dylib": "2997343e4c655b2224b82d601ee3c341c2ee702c0ef53f5d4cb1735b9e2ec83c",
        "lib/libgpg-error.0.dylib": "1fecdb9a0883b6a499a04397ae8d588a9d46d14a248994718b2c097d8cf7bf3d",
        "lib/libintl.8.dylib": "cc8e534ad77ec29c876c2f5bb18db12dd2233e462ba8c76a6f2be77ed16c1e32",
        "lib/libksba.8.dylib": "c8b96e3b6efb1c64469117e2abad7e0907a59b01163e03a6c10107b4fc92cd75",
        "lib/libnpth.0.dylib": "f1ddc020033ab1ace46978280e0d4f1f31823890400b13a9963eb04736b4773a",
        "lib/libreadline.8.dylib": "e9f1b74064190faedc5ea5d60e72d6fab73988d46c007ae597651bdfe5e7aa6f",
        "lib/libusb-1.0.0.dylib": "6410fc9ec79c570734265ec9e80a300ba808145686c1dad96e4fd64864a7328a",
        "pinentry-mac.app/Contents/Info.plist": "46b031cac3bf4f7aaaf40197c39990561000e2be3863b65c382cd3d4cbe0e610",
        "pinentry-mac.app/Contents/MacOS/pinentry-mac": "44113a624de959ed5f648fa8fb6934237dc7ab85570116c6a8db7918808a69ad",
        "pinentry-mac.app/Contents/Resources/Icon.icns": "cc0137307f8d960707f21e6b6651510ba102ef5c5ed7597407b50c9a30a1c998",
        "pinentry-mac.app/Contents/Resources/Main.nib/keyedobjects-101300.nib": "fa04db4f2d83c1f3c75da812da03ae48cbec17684610dda6829054c6c805da9e",
        "pinentry-mac.app/Contents/Resources/Main.nib/keyedobjects.nib": "8adcc0ba089d12970c6e8505cdf9e329926dc1a3e5c54f57af699524ee104d31",
        "pinentry-mac.app/Contents/Resources/Pinentry.nib/keyedobjects-101300.nib": "0d05232b3c5cba9451154f66577199057573335d88d58a5a1f5f5d4e0166aee1",
        "pinentry-mac.app/Contents/Resources/Pinentry.nib/keyedobjects.nib": "7cd836ced83db28f8d14c418ed024c00ceffe62c451e265f82f356e732c8c85a",
        "pinentry-mac.app/Contents/Resources/de.lproj/Localizable.strings": "d6dcdb014b7db9f3b5dd2aaff63f2b457ba795f25a043be41b73d30e3707450d",
        "pinentry-mac.app/Contents/Resources/en.lproj/Localizable.strings": "f15a0d06ec0bd04ed825b980640e8d40374874eeafaac94c739269907840bb5a",
        "pinentry-mac.app/Contents/_CodeSignature/CodeResources": "6b5a543af8cbd898453956989d303a6c6897bff382337e48024cd6f899b56b9f",
        "scdaemon": "705f422f171f3be6a1027cd953c3a05093fc9e5fb255d1d576a479d38630b6b4",
    ]

    static func validate(_ directory: URL) -> Bool {
        let resolved = directory.resolvingSymlinksInPath()
        guard let flags = try? directory.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey, .isSymbolicLinkKey]),
              flags.volumeIsLocal == true, flags.isUbiquitousItem != true, flags.isSymbolicLink != true else { return false }
        for (name, expected) in files {
            let url = resolved.appendingPathComponent(name)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size < 16_777_216, url.resolvingSymlinksInPath().path == url.path,
                  let data = try? Data(contentsOf: url),
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == expected else {
                return false
            }
        }
        return true
    }
}
