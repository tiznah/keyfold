import Foundation
import CryptoKit
import CoreGraphics
import ImageIO

/// An original 24 × 24 portrait. Keep the domain and trait indices stable so
/// nicknames, other contacts, process restarts and window sizes never affect it.
struct PixelPortrait {
    static let size = 24
    let pixels: [UInt32]

    init(fingerprint: String) {
        let normalized = fingerprint.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != ":" }
        let hash = SHA256.hash(data: Data(("Keyfold/portrait/1/" + normalized).utf8))
        var artist = Artist(seed: Array(hash))
        artist.paint()
        pixels = artist.grid
    }

    #if !PERSONAL
    func writePNG(to url: URL) throws {
        let bytes = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(encoder, image(scale: 32), nil)
        guard CGImageDestinationFinalize(encoder) else { throw CocoaError(.fileWriteUnknown) }
        try (bytes as Data).write(to: url, options: .atomic)
    }

    #endif

    /// Expand by whole pixels for display.
    func image(scale: Int = 1) -> CGImage {
        let width = Self.size * scale
        var rgba = [UInt8]()
        rgba.reserveCapacity(width * width * 4)
        for y in 0..<Self.size {
            var line = [UInt8]()
            line.reserveCapacity(width * 4)
            for color in pixels[(y * Self.size)..<((y + 1) * Self.size)] {
                let r = UInt8(color >> 16), g = UInt8((color >> 8) & 255), b = UInt8(color & 255)
                for _ in 0..<scale { line.append(r); line.append(g); line.append(b); line.append(255) }
            }
            for _ in 0..<scale { rgba.append(contentsOf: line) }
        }
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        return CGImage(width: width, height: width, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}

private struct Artist {
    typealias RGB = UInt32
    // Main, shade, accent. One outline color keeps the silhouettes readable at small sizes.
    typealias Ramp = (RGB, RGB, RGB)
    static let backgrounds: [RGB] = [
        0xB4D9F9,0xF9B9CC,0xA7DFD4,0xFFC990,0xC7BEFA,0x8DC2EE,0xA0E7F1,0xFFD76D,
        0xA9AFEC,0xA7DCA8,0xFFAF91,0xDAC2E7,0xF0B4E1,0x91CEC3,0xC5D8F5,0xB4CC77
    ]
    static let skins: [Ramp] = [
        (0xEBAD79,0xC27750,0xFFD29B),(0xAE6746,0x794133,0xDC9262),
        (0xFFCCA5,0xD68969,0xFFE1BC),(0x824D3B,0x563134,0xB87653),
        (0xCB885A,0x955439,0xF8B979),(0xFFC090,0xD77D55,0xFFDEAA),
        (0xF0A07B,0xB96954,0xFFC8A2),(0x97553C,0x683331,0xD3845C),
        (0xEDBD87,0xB37951,0xFFDFB3),(0x69D4BF,0x388A8B,0xAEFAD6),
        (0x86C6F1,0x527CC5,0xBEECFC),(0xB092E4,0x7956B6,0xE4C6FF)
    ]
    static let hairColors: [Ramp] = [
        (0x2D2840,0x1D1B2C,0x544768),(0x753C2D,0x452632,0xAD6240),
        (0xF4BD43,0xBB682B,0xFFE994),(0xED5539,0x982D40,0xFF9654),
        (0x6E50DA,0x3F2883,0xB28AFA),(0xF54A92,0xA52E62,0xFF99BB),
        (0x20ADAE,0x136076,0x72EDD8),(0xDFE5F2,0x8A8DB4,0xFFFFFF),
        (0x3D272B,0x241B25,0x744638),(0x2B3E65,0x17203D,0x48649A)
    ]
    static let accents: [Ramp] = [
        (0xFA524F,0xAD2D45,0xFF9D73),(0x3266DA,0x203887,0x68B1FD),
        (0xF6BA32,0xA66928,0xFFE48B),(0x15AD84,0x106262,0x68E8B1),
        (0x343448,0x242035,0x727895),(0x854DC8,0x4D337B,0xCC8DFD),
        (0xEE5592,0xAA2D61,0xFFA0C4),(0xF2F2E8,0x959FC6,0xFFFFFF)
    ]
    let seed: [UInt8]
    var grid = [RGB](repeating: 0, count: 576)
    let ink: RGB = 0x181624, white: RGB = 0xFFF9EE, gold: RGB = 0xFFD651
    var skin: Ramp { Self.skins[pick(1, Self.skins.count)] }
    var hair: Ramp { Self.hairColors[pick(2, Self.hairColors.count)] }
    var cloth: Ramp { Self.accents[pick(3, Self.accents.count)] }
    var cap: Ramp { Self.accents[pick(4, Self.accents.count)] }
    var style: Int { pick(5, 13) }
    func pick(_ index: Int, _ max: Int) -> Int { Int(seed[index]) % max }
    mutating func dot(_ x: Int, _ y: Int, _ c: RGB) { grid[y * 24 + x] = c }
    mutating func bar(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ c: RGB) {
        for j in y..<(y + height) { for i in x..<(x + width) { dot(i,j,c) } }
    }
    mutating func box(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ fill: RGB, edge: RGB? = nil) {
        bar(x, y, width, height, edge ?? ink)
        bar(x+1, y+1, width-2, height-2, fill)
    }
    // A pixel mask describes each hand-drawn layer. Periods leave the previous layer visible.
    mutating func stamp(_ x: Int, _ y: Int, _ mask: [String], _ palette: Ramp) {
        for (dy, row) in mask.enumerated() {
            for (dx, byte) in row.utf8.enumerated() {
                let color: RGB
                switch byte {
                case 35: color = ink        // #
                case 88: color = palette.0  // X
                case 115: color = palette.1 // s
                case 43: color = palette.2  // +
                case 119: color = white     // w
                case 103: color = gold      // g
                default: continue
                }
                dot(x + dx, y + dy, color)
            }
        }
    }
    mutating func paint() {
        bar(0,0,24,24,Self.backgrounds[pick(0, Self.backgrounds.count)])
        if [1,4,7,10].contains(style) {
            stamp(4,6,[
                "..############","..#sXXXXXXXXX#",".#sXXXXXXXXXX#",".#ssXXXXXXXXX#",
                ".#sssXXXXXXXXX#","#ssssXXXXXXXXX#","#sXssXXXXXXXXX#","#sXssXXXXXXXXX#",
                "#sXssXXXXXXXXX#","#sXssXXXXXXXXX#","#ssssXXXXXXXXX#","#sssXXXXXXXsXs#",
                "#sssssXXXXssXs#","#sssssssssssss#","###############"
            ],hair)
        }
        stamp(3,18,["......######",".....#ssssX#",".....#ssXXX#",".....#sXXXX#",".....#sXXXX#",".....#sXXXX#"],skin)
        stamp(2,20,[".....###.....##","...##XsX#...#X##",".##XX+XsX###XsXX##","#sXX+XXssXXXssXX+X#"],cloth)
        if pick(11,2) == 0 { bar(10,22,4,1,ink); bar(11,23,3,1,white) }
        stamp(6,5,[
            "...#########.","..#sXXXXXXXX#",".#sXXXXXXXXX#","#ssXXXXXXXXX#",
            "#ssXXXXXXXX+#","#ssXXXXXXXXX#","#ssXXXXXXXXX#","#ssXXXXXXXXX#",
            "#ssXXXXXXXXX#","#ssXXXXXXXXX#",".#sXXXXXXXXX#",".#sXXXXXXXXX#",
            "..#sXXXXXXXX#","...#sXXXXXX#.","....#######.."
        ],skin)
        // Ear, nose, cheek shadow.
        stamp(5,12,[".##.","#XX#","#XsX",".#sX","..##"],skin)
        bar(14,14,1,2,skin.1); dot(15,15,skin.1)
        if pick(9,4) == 1 { dot(10,14,skin.1); dot(11,15,skin.1); dot(12,14,skin.1); dot(17,14,skin.1) }
        let beard = pick(7,7)
        if beard == 1 || beard == 2 {
            stamp(8,15,["X.........","sX..XXXXXX","ssXXXXXXXs",".ssXXXXss.","..#sssss#.","...#####.."],hair)
        } else if beard == 3 { bar(12,16,5,1,hair.1) }
        let mouth: RGB = beard == 0 ? 0xAC3459 : ink
        bar(13,17,3,1,mouth)
        if pick(12,4) == 0 { dot(12,16,mouth) }
        if pick(8,3) == 0 { bar(7,15,1,3,gold); dot(7,15,white) }
        else if pick(8,3) == 1 { dot(7,15,white) }
        hairStyle()
        eyes()
        if pick(10,5) == 0 {
            bar(7,6,2,8,ink); bar(8,5,2,1,ink); bar(8,7,1,5,cloth.0)
            box(4,11,5,6,cloth.0); bar(5,12,1,4,cloth.2); bar(7,13,1,3,cloth.1)
        }
        if pick(13,2) == 1 {
            for y in 0..<24 { for x in 0..<12 { grid.swapAt(y*24+x,y*24+23-x) } }
        }
    }
    mutating func eyes() {
        let type = pick(6, 12)
        bar(10,10,3,1,hair.1); bar(16,10,2,1,hair.1)
        if type < 5 {
            bar(10,12,3,1,white); bar(16,12,2,1,white)
            bar(12,12,1,2,ink); bar(17,12,1,2,ink)
            if type == 0 { bar(10,11,3,1,ink); bar(16,11,2,1,ink) }
            if type == 1 { dot(10,13,skin.1); dot(16,13,skin.1) }
            if type == 2 { bar(9,14,3,1,0xE56468); dot(17,14,0xE56468) }
            if type == 3 { dot(10,9,ink); dot(12,10,skin.0) }
            return
        }
        bar(7,11,12,1,ink)
        switch type {
        case 5,6:
            stamp(9,11,["###########","#s#+#.#s#+#",".###...###."],(ink,0x3F4E79,0x7289A5))
        case 7:
            stamp(9,11,["wwwwwwwwwww","w+XXwww+ssw","wXXXw.wsssw","wwwww.wwwww"],(0xF34155,0x219FD8,white))
        case 8:
            stamp(9,11,["###########","#++++++w++#","#sXwwXXXXX#",".#########."],(0x27D4D2,0x2876BB,0xB4FFF9))
        case 9:
            stamp(9,10,[".###...###.","#+XX###XX+#","#XXX#.#XXX#",".###...###."],(0xE0659A,ink,0xFFB0CA))
        case 10:
            stamp(9,10,["#####.#####","#w.X###w.X#","#..X#.#..X#","#####.#####"],(ink,ink,white))
        default:
            stamp(9,11,["###########","#w+XXXX+Xw#",".#########."],(0xED5346,ink,0xFFA045))
        }
    }
    mutating func hairStyle() {
        switch style {
        case 0: // Tall crest
            stamp(8,1,["...##.##","..#X##X#",".#+XX+X##","#++XXXXX#",".#XXXXXs#","..#sXXXs#","...#sss#","....###"],hair)
        case 1: // Twin buns and fringe
            for x in [3,14] {
                stamp(x,2,[".####.","#X++X#","#+XXX#","#XXXs#","#XXss#",".####."],hair)
            }
            stamp(5,4,["....########","..##XXXXXXXX#",".#XX++XXXXXXX#","#sXXXXXXXXXXX#","#sXXX##XX#XXX#","#sXX#..##.###.","#sX#","#sX#"],hair)
        case 2: // Ribbed beanie
            stamp(5,2,["....######","..##+XXXXX##",".#sXXXXXXXXX#","#ssXX+XX+XXX#","#ssXXXXXXXXXX#","##############","#sX+XX+XX+XXX#","#ssssssssssss#","##############","##"],cap)
            bar(14,8,3,2,white); dot(15,8,ink)
        case 3: // Curly high top
            stamp(4,2,["....###.####.","..##XXX#XXXX##",".#XX+XXXX+XXXX#","#X+XXXX+XXXXXX#","#XXXX+XXXXXXsX#","#sXXXXXXXXXsss#","#ssXXXXss##ss#",".#sss##ss#.##",".#ss#..##.",".#s#"],hair)
        case 4: // Sideswept bob
            stamp(4,3,["....########","..##XXXX++XX##",".#XXXX++XXXXXX#","#XXX++XXXXXXXX#","#sX+XXXXXXXXss#","#sXXXXXXXX###s#","#sXXXXXX##...#","#sXXXX##","#sXXs#","#sXX#","#sXs#","#sXs#","#sXs#","#sXs#","#sXs#","#sXs#","#sss#",".###"],hair)
        case 5: // Baseball cap
            stamp(4,2,[".....######","...##XXXXXX##","..#sXXXXwwXXX#",".#ssXXXwXXwXXX#",".#sXXXXXwwXXXX#",".#sXXXXXXXXXXX####","..#################","..#XXX#","..#ss#","..#s#"],cap)
        case 6: // Spikes
            stamp(5,1,["....#...#..#","...#X#.#X##X#",".#.#X##X+XX+#.#",".##X+XXXXXX+##X#","#XXXXXXXXXXXXX#",".#XXXXXXXXXXs#",".#sXXXssXss##",".#sXX#..##.",".#sX#",".#s#",".##"],hair)
        case 7: // Silk headband
            stamp(5,3,["....#######","..##XXXXXXXX#",".#sXX+++XXXXX#","#sXXXXXXXXXXX#","#sXXXXXXXXXXX#"],hair)
            stamp(2,7,[".##.#############","#XX#XsXXwXXXwXXs#",".###+XXwXXXwXXss#",".#X##############","#Xs#","#s#","##"],cap)
        case 8: // Taper
            stamp(6,3,["...#########","..#XX++XXXXX#",".#X+XXXXXXXX#","#sXXXXXXXXXX#","#sXXX########","#sXX#","#ss#","#s#","##"],hair)
        case 9: // Bucket hat
            stamp(3,3,["....#########","...#X++XXXXXX#","...#XXXXXXXXX#","..#sXXXXXXXXXX#","..#sssssssssss#",".#XXXXXXXXXXXXX#","#ssXXXXXXXXXXXXX#","#################"],cap)
            bar(12,5,3,2,white); dot(13,6,ink)
        case 10: // Curls
            stamp(3,2,["....###.####","..##XXX#XXXX##",".#X++XXX++XXXX#","#XXXX+XXXXXXsXX#","#XX+XXXXXsXXXXs#","#XXXXXXXXXXXss#","#sXXsXX##XX##X#","#sXXXX#..##..#","#XsXXs#","#sXXX#","#sXX#","#sXX#","#sXXs#","#sXXX#",".#sX#"],hair)
        case 11: // Flat top with a shaved line
            stamp(5,3,[".############","#X+++++XXXXXX#","#XXXXXXXXXXXX#","#sXXXXXXXXXXX#","#sXXXXXXXXXXX#","#ssXX########","#sss#","#ss#",".##"],hair)
            bar(6,8,3,1,skin.0)
        default: // Side part and tied topknot
            stamp(3,1,["..####",".#X++X#","#XXXXs#","#XXXss#####",".##s#XXXXXX###","..##XX++++XXXX#","..#sXXXXXXXsXX#","..#sXXXX####ss#","..#sXXX#....##","..#sXX#","..#ss#","...##"],hair)
            bar(7,4,2,1,cap.0)
        }
    }
}
