import SwiftUI

extension Color {
    init(_ hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255,
                  green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: 1)
    }
    // Semantic, dynamic colors are shared by AppKit and SwiftUI. Keep the
    // pixel portraits and app artwork independent of the selected appearance.
    private static func pair(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
    static let canvas      = pair(0x000000, 0xFFFFFF)
    static let surface     = pair(0x101113, 0xFFFFFF)
    static let elevated    = pair(0x191B1E, 0xF5F7F8)
    static let well        = pair(0x17191C, 0xEFF3F4)
    static let control     = pair(0x222529, 0xEFF3F4)
    static let segment     = pair(0x2C3035, 0xE4EBEF)
    static let controlLine = pair(0x383C40, 0xCFD9DE)
    static let ink         = pair(0xF2F4F5, 0x0F1419)
    static let muted       = pair(0x939BA2, 0x536471)
    static let hint        = pair(0x858D95, 0x5E6F7A)
    static let line        = pair(0x282B2F, 0xE4E9EC)
    static let blueInk     = pair(0x36ACFA, 0x0077C8)
    static let blueFill    = pair(0x1D9BF0, 0x108ADE)
    static let focus       = pair(0x1D9BF0, 0x168DDE)
    static let accentWash  = pair(0x0B2538, 0xE7F5FF)
    static let selectedRow = pair(0x151719, 0xF2F6F8)
    static let outgoing    = pair(0x138CED, 0x117FDC)
    static let incoming    = pair(0x212327, 0xEFF3F4)
    static let danger      = pair(0xFF697D, 0xC31742)
    static let warning     = pair(0xFFC36D, 0x875214)
    static let warningWash = pair(0x302617, 0xFFF4DB)
    static let success     = pair(0x47CF9B, 0x00795D)
    static let successWash = pair(0x0C3028, 0xDFF7F0)
}

// The fold in the envelope meets a keyhole. The cutout uses the backdrop
// so the same mark works as a small monochrome symbol and a large app icon.
struct Mark: View {
    let size: CGFloat
    var body: some View {
        Canvas { context, bounds in
            let scale = bounds.width / 100
            context.scaleBy(x: scale, y: scale)
            context.fill(Path(roundedRect: CGRect(x: 2, y: 14, width: 96, height: 72),
                              cornerRadius: 16), with: .foreground)
            context.blendMode = .destinationOut
            var seam = Path()
            seam.move(to: CGPoint(x: -1, y: 22))
            seam.addLine(to: CGPoint(x: 50, y: 53))
            seam.addLine(to: CGPoint(x: 101, y: 22))
            context.stroke(seam, with: .color(.white), lineWidth: 6)
            context.fill(Path(ellipseIn: CGRect(x: 39, y: 43, width: 22, height: 22)), with: .color(.white))
            var keyhole = Path()
            keyhole.move(to: CGPoint(x: 46, y: 57))
            keyhole.addLine(to: CGPoint(x: 54, y: 57))
            keyhole.addLine(to: CGPoint(x: 57, y: 73))
            keyhole.addLine(to: CGPoint(x: 43, y: 73))
            keyhole.closeSubpath()
            context.fill(keyhole, with: .color(.white))
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}
