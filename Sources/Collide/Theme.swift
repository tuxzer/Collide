import AppKit
import SwiftUI
import CollideCore

/// The "Grove" look: pastel forest greens, a grainy sidebar, content on a
/// floating near-white card.
enum Grove {
    static let sidebar = Color(hex: 0xC9E0CC)
    static let backdrop = Color(hex: 0xE4ECE3)
    static let card = Color(hex: 0xF8FAF7)
    static let ink = Color(hex: 0x1F3A2E)
    static let inkSoft = Color(hex: 0x24402F)
    static let muted = Color(hex: 0x4A6656)
    static let mutedSide = Color(hex: 0x3F5A4C)
    static let accent = Color(hex: 0x3E7A5A)
    static let accentDeep = Color(hex: 0x2F5D46)
    static let border = Color(hex: 0xE3EAE4)
    static let divider = Color(hex: 0xEDF2EE)
    static let pill = Color(hex: 0xE1EFE3)
    static let segTrack = Color(hex: 0xE8EFE8)
    static let toggleOff = Color(hex: 0xD5DDD6)
    static let previewBG = Color(hex: 0xDCE9DE)
    static let tileBG = Color(hex: 0xE4EEE5)
    static let selRing = Color(hex: 0xD6E8DA)
    static let mainCell = Color(hex: 0x8DBF9A)
    static let mainCellOn = Color(hex: 0x6FA883)
    static let mainCellOff = Color(hex: 0xB5D6BC)

    // Popup (warm paper)
    static let paper = Color(hex: 0xFBFAF6)
    static let paperInk = Color(hex: 0x1F2A24)
    static let paperMuted = Color(hex: 0x5A665F)
    static let paperDivider = Color(hex: 0xECE9E0)
    static let paperHover = Color(hex: 0xEDEAE1)
    static let paperPreview = Color(hex: 0xDCE7DB)
    static let paperTile = Color(hex: 0xE6ECE3)
    static let popupMainCell = Color(hex: 0xA9CFB2)

    static func heading(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded) }

    /// Fine monochrome noise, tiled over flat colour for the grainy feel.
    static let grain: NSImage = {
        let side = 180
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: side * 4, bitsPerPixel: 32)!
        var rng = SeededRandom(seed: 0xC011_1DE)  // same grain every launch
        let p = rep.bitmapData!
        for i in 0..<(side * side) {
            let light = Bool.random(using: &rng)
            let a = UInt8.random(in: 0...22, using: &rng)
            let v: UInt8 = light ? 255 : 20
            // Premultiplied RGBA.
            let pv = UInt8(Int(v) * Int(a) / 255)
            p[i * 4] = pv; p[i * 4 + 1] = pv; p[i * 4 + 2] = pv; p[i * 4 + 3] = a
        }
        let img = NSImage(size: NSSize(width: side, height: side))
        img.addRepresentation(rep)
        return img
    }()
}

/// Tiny deterministic generator (SplitMix64).
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// Tiled grain on top of a flat colour.
struct Grainy: View {
    var color: Color
    var body: some View {
        color.overlay(Image(nsImage: Grove.grain).resizable(resizingMode: .tile))
    }
}

// MARK: Controls

/// The pill toggle from the mockup (44×26, green when on).
struct GroveToggle: View {
    @Binding var isOn: Bool
    var label: String
    var body: some View {
        Button { withAnimation(.easeOut(duration: 0.18)) { isOn.toggle() } } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Grove.accent : Grove.toggleOff)
                Circle().fill(.white).frame(width: 20, height: 20)
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1).padding(3)
            }
            .frame(width: 44, height: 26)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// Segmented control: white raised pill on a pale green track.
struct GroveSegmented<T: Hashable>: View {
    @Binding var selection: T
    var options: [(T, String)]
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let (value, title) = option
                let on = value == selection
                Button { selection = value } label: {
                    Text(title).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(on ? Grove.ink : Grove.mutedSide)
                        .padding(.horizontal, 14).frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.white : .clear)
                            .shadow(color: Grove.ink.opacity(on ? 0.15 : 0), radius: 1.5, y: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10).fill(Grove.segTrack))
    }
}

/// Key cap, e.g. ⌃ ⌥ Space.
struct KeyCap: View {
    var text: String
    var dark = false
    var body: some View {
        Text(text).font(.system(size: dark ? 11 : 12, weight: .semibold))
            .foregroundStyle(dark ? Color.white : Grove.inkSoft)
            .padding(.horizontal, dark ? 5 : 6)
            .frame(minWidth: dark ? 22 : 26, minHeight: dark ? 22 : 26)
            .background(
                RoundedRectangle(cornerRadius: dark ? 6 : 7)
                    .fill(dark ? Color.white.opacity(0.18) : Color.white)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(dark ? .clear : Color(hex: 0xD9E2DB)))
                    .shadow(color: dark ? .clear : Color(hex: 0xC9D4CC), radius: 0, y: 1)
            )
    }
}

struct ValuePill: View {
    var text: String
    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(Grove.ink)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(Grove.pill))
    }
}

struct GroveCard<Content: View>: View {
    var padding: EdgeInsets = EdgeInsets(top: 18, leading: 18, bottom: 18, trailing: 18)
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(.white))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Grove.border))
    }
}

// MARK: Layout preview

/// Mini drawing of a layout: rounded cells with the gap, slot 0 tinted.
struct LayoutPreview: View {
    var cells: [UnitRect]
    var gap: CGFloat
    var mainColor: Color
    var cellRadius: CGFloat = 5
    var labels: [String] = []

    var body: some View {
        GeometryReader { geo in
            let pad = max(3, gap)
            let area = Rect(x: 0, y: 0, width: geo.size.width, height: geo.size.height)
            let frames = LayoutMath.frames(for: cells, in: area, gap: gap, edge: pad)
            ZStack(alignment: .topLeading) {
                ForEach(frames.indices, id: \.self) { i in
                    let f = frames[i]
                    RoundedRectangle(cornerRadius: cellRadius)
                        .fill(i == 0 ? mainColor : Color.white)
                        .shadow(color: Color(hex: 0x1F3A2E, opacity: 0.18), radius: 1, y: 1)
                        .overlay(alignment: .topLeading) {
                            if i < labels.count {
                                Text(labels[i]).font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Grove.inkSoft).lineLimit(1)
                                    .padding(.horizontal, 8).padding(.vertical, 6)
                            }
                        }
                        .frame(width: f.width, height: f.height)
                        .offset(x: f.minX, y: f.minY)
                }
            }
        }
    }
}

// MARK: Menu bar icon

enum MenuBarIcon {
    /// Monochrome template version of the logo: a window outline with a
    /// solid window merging into it from the bottom right.
    static let image: NSImage = {
        let img = NSImage(size: NSSize(width: 18, height: 16), flipped: true) { _ in
            NSColor.black.setStroke()
            let back = NSBezierPath(roundedRect: NSRect(x: 1.75, y: 1.75, width: 10, height: 8.5), xRadius: 2.6, yRadius: 2.6)
            back.lineWidth = 1.5
            back.stroke()
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 6.5, y: 6, width: 10.5, height: 8.75), xRadius: 2.6, yRadius: 2.6).fill()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Collide"
        return img
    }()
}
