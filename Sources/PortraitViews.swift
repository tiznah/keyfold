import SwiftUI

struct PixelAvatar: View {
    let fingerprint: String
    var side: CGFloat = 48
    @Environment(\.displayScale) private var displayScale
    var body: some View {
        Group {
            if fingerprint.isEmpty {
                ZStack {
                    Color.elevated
                    Image(systemName: "tray").font(.system(size: side * 0.42)).foregroundStyle(Color.muted)
                }
            } else {
                let factor = max(1, Int((side * displayScale / CGFloat(PixelPortrait.size)).rounded()))
                let raster = PixelPortrait(fingerprint: fingerprint).image(scale: factor)
                Image(decorative: raster, scale: displayScale)
                    .interpolation(.none).resizable().antialiased(false)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side > 96 ? 18 : side / 2, style: .circular))
        .accessibilityHidden(true)
    }
}

struct PortraitButton: View {
    let item: Conversation
    @LocalState private var showing = false
    var body: some View {
        Button { showing.toggle() } label: {
            PixelAvatar(fingerprint: item.fingerprint, side: 42).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show avatar for " + item.label)
        .help("View the pixel portrait and full fingerprint")
        .popover(isPresented: $showing) {
            PortraitPanel(item: item)
        }
    }
}

struct PortraitPanel: View {
    let item: Conversation
    var body: some View {
        VStack(alignment: .center, spacing: 0) {
            PixelAvatar(fingerprint: item.fingerprint, side: 216)
            HStack(spacing: 5) {
                Text(item.label).font(.system(size: 19, weight: .semibold, design: .rounded)).foregroundStyle(Color.ink)
                    .multilineTextAlignment(.center).lineLimit(2).help(item.label)
                if item.isVerified { VerifiedSeal(contact: item) }
            }.padding(.top, 17)
            Text("PGP fingerprint")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.muted).padding(.top, 16)
            Text(verbatim: item.formattedFingerprint).multilineTextAlignment(.center)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced)).foregroundStyle(Color.ink)
                .lineSpacing(4).padding(.top, 7)
        }.frame(width: 216).padding(21).background(Color.surface)
    }
}
