import Foundation
import CryptoKit
import ImageIO

@main
struct AvatarCheck {
    static func main() {
        let id = "D41A15AF2F44F367D52FF3A9D2D5D6D5F8FBC3A5"
        let face = PixelPortrait(fingerprint: id)
        precondition(face.pixels == PixelPortrait(fingerprint: id.lowercased()).pixels)
        precondition(face.pixels == PixelPortrait(fingerprint: " D41A 15AF 2F44 F367 D52F F3A9 D2D5 D6D5 F8FB C3A5 ").pixels)
        precondition(face.pixels != PixelPortrait(fingerprint: String(repeating:"0",count:32) + id.suffix(8)).pixels)
        let pngImage = face.image(scale:32)
        precondition(pngImage.width == 768 && pngImage.height == 768)
        let path = URL(fileURLWithPath: CommandLine.arguments[1])
        try! face.writePNG(to: path)
        let bytes = try! Data(contentsOf: path)
        let src = CGImageSourceCreateWithData(bytes as CFData, nil)!
        let saved = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        precondition(saved.width == 768 && saved.height == 768 && bytes.range(of: Data(id.utf8)) == nil)
        var faces = Set<Data>()
        for i in 0..<1000 {
            let f = PixelPortrait(fingerprint: String(format: "%040d", i))
            precondition(f.pixels.count == 24*24 && f.pixels.allSatisfy { $0 > 0 && $0 <= 0xffffff })
            faces.insert(Data(SHA256.hash(data: f.pixels.withUnsafeBytes { Data($0) })))
        }
        precondition(faces.count >= 995)
        let signature = SHA256.hash(data: face.pixels.withUnsafeBytes { Data($0) }).prefix(8)
        print("PASS  Normalized fingerprints, full-key variation, 768 px output and \(faces.count) unique test portraits")
        print("Test portrait checksum " + signature.map { String(format: "%02x", $0) }.joined())
    }
}
