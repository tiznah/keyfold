import AppKit
import SwiftUI

@main
struct RenderIcon {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        for pointSize in [16, 32, 128, 256, 512] {
            for scale in [1,2] {
                let s = CGFloat(pointSize)
                let shape = RoundedRectangle(cornerRadius: s * 0.184, style: .continuous)
                let icon = shape.fill(LinearGradient(colors: [Color(0x29ADF7), Color(0x087EE6)],
                                                     startPoint: .top, endPoint: .bottom))
                    .frame(width: s * 0.818, height: s * 0.818)
                    .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: s * 0.007))
                    .overlay(Mark(size: s * 0.525).foregroundStyle(.white))
                    .shadow(color: .black.opacity(0.18), radius: s * 0.02, y: s * 0.024)
                    .frame(width: s, height: s)
                let renderer = ImageRenderer(content: icon)
                renderer.scale = CGFloat(scale)
                guard let cg = renderer.cgImage,
                      let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let suffix = scale == 1 ? "" : "@2x"
                let file = "icon_" + String(pointSize) + "x" + String(pointSize) + suffix + ".png"
                try png.write(to: folder.appendingPathComponent(file))
            }
        }
    }
}
