// H · Floe design prototype.
//
// A throwaway native rendering of the redesign's key screens, so the design can
// be judged in real Liquid Glass and real SF Symbols instead of an HTML
// imitation. It is NOT the app: nothing here records, transcribes or stores.
//
//   redesign/prototype/build.sh
//   redesign/prototype/run.sh          look at it: arrows change the screen, D the appearance
//   redesign/prototype/shoot-all.sh    photograph every screen, light and dark
//   redesign/prototype/crops.sh        close-ups of those photographs
//
// This file is the kit: tokens, the mark, the pup's scene and the controls.
// Screens.swift lays out the six screens; App.swift is the window.

import AppKit
import SwiftUI

// MARK: - Tokens

func hex(_ value: UInt32, _ alpha: Double = 1) -> Color {
    Color(.sRGB,
          red: Double((value >> 16) & 0xFF) / 255,
          green: Double((value >> 8) & 0xFF) / 255,
          blue: Double(value & 0xFF) / 255,
          opacity: alpha)
}

struct Palette {
    let isDark: Bool
    let pageTop, pageBottom: Color
    /// What the user wrote.
    let ink: Color
    /// What Seal wrote.
    let soft: Color
    let secondary: Color
    let hairline: Color
    /// A quiet fill for wells and unselected controls.
    let well: Color
    let waterTop, waterBottom, iceEdge, iceLine: Color
    let floeTop, floeTopShade, floeSide, floeSideShade, floeShadow: Color
    let lime, onLime: Color
    let chipText, chipFill: Color
    let you, them, third, record, star: Color

    static let light = Palette(
        isDark: false,
        pageTop: hex(0xF9FBFC), pageBottom: hex(0xEAF1F4),
        ink: hex(0x0C1B22), soft: hex(0x33464E), secondary: hex(0x45565E),
        hairline: hex(0x0C1B22, 0.09), well: hex(0x0C1B22, 0.06),
        waterTop: hex(0xD4E6ED), waterBottom: hex(0xBAD4DF),
        iceEdge: hex(0xFFFFFF), iceLine: hex(0x8CB2C2, 0.6),
        floeTop: hex(0xFFFFFF), floeTopShade: hex(0xEEF5F8),
        floeSide: hex(0xCFE2EA), floeSideShade: hex(0xAFCBD8), floeShadow: hex(0x164A62, 0.30),
        lime: hex(0xD3F36B), onLime: hex(0x1D3A08),
        chipText: hex(0x0F5F68), chipFill: hex(0x0F6E78, 0.11),
        you: hex(0x0C1B22), them: hex(0x1F7FA8), third: hex(0x2E7D5B),
        record: hex(0xE8402E), star: hex(0xB07908))

    static let dark = Palette(
        isDark: true,
        pageTop: hex(0x050B10), pageBottom: hex(0x0A1B24),
        ink: hex(0xF7FBFC), soft: hex(0xB8C8CD), secondary: hex(0x9FB2B8),
        hairline: hex(0xFFFFFF, 0.10), well: hex(0xFFFFFF, 0.10),
        waterTop: hex(0x154354), waterBottom: hex(0x0B2835),
        iceEdge: hex(0xC3D8E0), iceLine: hex(0xFFFFFF, 0.35),
        floeTop: hex(0xF4F9FB), floeTopShade: hex(0xCADCE4),
        floeSide: hex(0x7FA3B2), floeSideShade: hex(0x557C8D), floeShadow: hex(0x000000, 0.5),
        lime: hex(0xD3F36B), onLime: hex(0x0A1A14),
        chipText: hex(0x0A1A14), chipFill: hex(0xD3F36B),
        you: hex(0xD3F36B), them: hex(0x8FD0F2), third: hex(0x5FD3C0),
        record: hex(0xFF5A46), star: hex(0xE8B955))
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette.light
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

enum Type {
    static func title(_ size: CGFloat = 46) -> Font { .system(size: size, weight: .bold) }
    static let lead = Font.system(size: 20)
    static let row = Font.system(size: 17)
    static let body = Font.system(size: 15.5)
    static let meta = Font.system(size: 13.5)
    static let label = Font.system(size: 13, weight: .semibold)
}

/// Where the window's own furniture sits, so every screen agrees.
enum Chrome {
    /// Centre line of the title bar. The traffic lights sit on it.
    static let barCentre: CGFloat = 26
    /// Gap between the window's edge and a floating panel or a top button.
    static let inset: CGFloat = 8
    /// Corner of a panel that sits `inset` inside the window's own corner.
    static let panelCorner: CGFloat = 18
    /// Top of a 36-point glass button centred on the bar.
    static let buttonTop: CGFloat = barCentre - 18
    /// Left edge of the first button after the traffic lights.
    static let afterLights: CGFloat = 92
    /// Top of the one capsule.
    static let capsuleTop: CGFloat = 718
    /// Top of the line of words between the pup and the capsule.
    static let captionTop: CGFloat = 690
}

// MARK: - The mark (same geometry as Sources/SealMark.swift)

struct SealMark: Shape {
    /// The small cut from Brand/BRAND.md, for 20 points and below: whiskers
    /// dropped, eyes and nose enlarged.
    var small = false

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 160
        let transform = CGAffineTransform(translationX: rect.midX - 120 * scale, y: rect.midY - 120 * scale)
            .scaledBy(x: scale, y: scale)
        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: 40, y: 40, width: 160, height: 160), transform: transform)
        let eye: CGFloat = small ? 22 : 18
        let leftEye: CGFloat = small ? 77 : 81
        for centerX in [leftEye, 240 - leftEye] {
            path.addEllipse(in: CGRect(x: centerX - eye, y: 104 - eye, width: eye * 2, height: eye * 2),
                            transform: transform)
        }
        path.addPath(small ? Self.largeNose : Self.nose, transform: transform)
        if !small { path.addPath(Self.whiskers, transform: transform) }
        return Path(path)
    }

    private static let largeNose: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 97, y: 141))
        p.addQuadCurve(to: CGPoint(x: 108, y: 131), control: CGPoint(x: 97, y: 131))
        p.addQuadCurve(to: CGPoint(x: 120, y: 138), control: CGPoint(x: 115, y: 131))
        p.addQuadCurve(to: CGPoint(x: 132, y: 131), control: CGPoint(x: 125, y: 131))
        p.addQuadCurve(to: CGPoint(x: 143, y: 141), control: CGPoint(x: 143, y: 131))
        p.addQuadCurve(to: CGPoint(x: 128, y: 160), control: CGPoint(x: 143, y: 152))
        p.addQuadCurve(to: CGPoint(x: 112, y: 160), control: CGPoint(x: 120, y: 164.5))
        p.addQuadCurve(to: CGPoint(x: 97, y: 141), control: CGPoint(x: 97, y: 152))
        p.closeSubpath()
        return p
    }()

    private static let nose: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 104, y: 142))
        p.addQuadCurve(to: CGPoint(x: 112.5, y: 134), control: CGPoint(x: 104, y: 134))
        p.addQuadCurve(to: CGPoint(x: 120, y: 139), control: CGPoint(x: 117, y: 134))
        p.addQuadCurve(to: CGPoint(x: 127.5, y: 134), control: CGPoint(x: 123, y: 134))
        p.addQuadCurve(to: CGPoint(x: 136, y: 142), control: CGPoint(x: 136, y: 134))
        p.addQuadCurve(to: CGPoint(x: 125.5, y: 156.5), control: CGPoint(x: 136, y: 150.5))
        p.addQuadCurve(to: CGPoint(x: 114.5, y: 156.5), control: CGPoint(x: 120, y: 159.5))
        p.addQuadCurve(to: CGPoint(x: 104, y: 142), control: CGPoint(x: 104, y: 150.5))
        p.closeSubpath()
        return p
    }()

    private static let whiskers: CGPath = {
        let strokes = CGMutablePath()
        let runs: [(CGPoint, CGPoint, CGPoint)] = [
            (CGPoint(x: 95, y: 147), CGPoint(x: 76, y: 150), CGPoint(x: 58, y: 156)),
            (CGPoint(x: 97, y: 157), CGPoint(x: 83, y: 165), CGPoint(x: 72, y: 174)),
            (CGPoint(x: 145, y: 147), CGPoint(x: 164, y: 150), CGPoint(x: 182, y: 156)),
            (CGPoint(x: 143, y: 157), CGPoint(x: 157, y: 165), CGPoint(x: 168, y: 174)),
        ]
        for (start, control, end) in runs {
            strokes.move(to: start)
            strokes.addQuadCurve(to: end, control: control)
        }
        return strokes.copy(strokingWithWidth: 6, lineCap: .round, lineJoin: .round, miterLimit: 10)
    }()
}

struct MarkView: View {
    var size: CGFloat
    var color: Color
    var body: some View {
        SealMark(small: size <= 20)
            .fill(color, style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
            .accessibilityLabel("Seal")
    }
}

// MARK: - The pup and its floe

enum Pup: String {
    case asleep = "mascot-sleeping"
    case awake = "mascot-listening"
    case notes = "mascot-notes"
    case shield = "mascot-shield"

    var aspect: CGFloat {
        switch self {
        case .asleep: return 1600.0 / 750.0
        case .awake: return 1400.0 / 819.0
        case .notes: return 420.0 / 274.0
        case .shield: return 420.0 / 329.0
        }
    }

    var image: NSImage? {
        let dir = ProcessInfo.processInfo.environment["SEAL_PROTO_ASSETS"] ?? "Brand"
        return NSImage(contentsOfFile: "\(dir)/\(rawValue).png")
    }
}

/// The two voices as lines on the water: the call above, you below.
struct VoiceLines: View {
    @Environment(\.palette) private var p

    private static let call: [CGFloat] = [3, 4, 6, 9, 12, 15, 18, 14, 10, 13, 17, 20, 16, 12, 9, 13, 16, 12, 8, 6, 5, 7, 5, 3, 2]
    private static let mine: [CGFloat] = [2, 2, 3, 3, 4, 4, 3, 5, 7, 6, 4, 3, 5, 8, 9, 7, 5, 4, 3, 3, 2, 2, 2, 1, 1]

    private func wave(_ amplitudes: [CGFloat], baseline: CGFloat) -> Path {
        var path = Path()
        var x: CGFloat = 0
        path.move(to: CGPoint(x: 0, y: baseline))
        for (index, amplitude) in amplitudes.enumerated() {
            let sign: CGFloat = index.isMultiple(of: 2) ? -1 : 1
            path.addQuadCurve(to: CGPoint(x: x + 32, y: baseline),
                              control: CGPoint(x: x + 16, y: baseline + sign * amplitude))
            x += 32
        }
        return path
    }

    private func fade(_ color: Color) -> LinearGradient {
        LinearGradient(stops: [
            .init(color: color.opacity(0), location: 0),
            .init(color: color, location: 0.18),
            .init(color: color, location: 0.82),
            .init(color: color.opacity(0), location: 1),
        ], startPoint: .leading, endPoint: .trailing)
    }

    var body: some View {
        ZStack {
            wave(Self.call, baseline: 26).stroke(fade(p.them), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            wave(Self.mine, baseline: 40).stroke(fade(p.you), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        .frame(width: 800, height: 60)
        .accessibilityLabel("The water line moves with the voices")
    }
}

/// The water at the foot of the window, the floe on it, and the pup on the floe.
/// Laid out in the window's own 1280 x 800 coordinates. The water never moves:
/// pages and sheets slide over it, and only the floe drifts to where there is room.
struct FloeScene: View {
    var pup: Pup
    /// Centre of the floe, in window points.
    var floeX: CGFloat = 640
    /// Top of the floe's upper face.
    var floeY: CGFloat = 618
    var floeWidth: CGFloat = 340
    var pupWidth: CGFloat = 216
    /// How far the pup's lowest point sits below the floe's top edge.
    var pupSink: CGFloat = 27
    var bayX: CGFloat = 640
    var bayTop: CGFloat = 584
    var voices = false

    @Environment(\.palette) private var p

    private let radius: CGFloat = 1600

    var body: some View {
        let floeHeight = floeWidth * 46 / 340
        let pupHeight = pupWidth / pup.aspect
        ZStack {
            // The ice edge: a thin line, a white band, then the water.
            Circle().fill(p.iceLine)
                .frame(width: radius * 2, height: radius * 2)
                .position(x: bayX, y: bayTop - 7 + radius)
            Circle().fill(p.iceEdge)
                .frame(width: radius * 2, height: radius * 2)
                .position(x: bayX, y: bayTop - 6 + radius)
            Circle()
                .fill(LinearGradient(stops: [
                    .init(color: p.waterTop, location: 0),
                    .init(color: p.waterBottom, location: 230 / (radius * 2)),
                    .init(color: p.waterBottom, location: 1),
                ], startPoint: .top, endPoint: .bottom))
                .frame(width: radius * 2, height: radius * 2)
                .position(x: bayX, y: bayTop + radius)

            if voices {
                VoiceLines().position(x: floeX, y: floeY + 40)
            }

            // The floe: a soft shadow on the water, a side face, a top face.
            Ellipse().fill(p.floeShadow)
                .frame(width: floeWidth * 1.08, height: floeHeight * 0.8)
                .blur(radius: 12)
                .position(x: floeX, y: floeY + floeHeight / 2 + 16)
            Ellipse().fill(LinearGradient(colors: [p.floeSide, p.floeSideShade], startPoint: .top, endPoint: .bottom))
                .frame(width: floeWidth, height: floeHeight)
                .position(x: floeX, y: floeY + floeHeight / 2 + 10)
            Ellipse().fill(LinearGradient(colors: [p.floeTop, p.floeTopShade], startPoint: .top, endPoint: .bottom))
                .frame(width: floeWidth, height: floeHeight)
                .position(x: floeX, y: floeY + floeHeight / 2)

            if let image = pup.image {
                // Where the pup touches the ice.
                Ellipse().fill(Color.black.opacity(p.isDark ? 0.22 : 0.10))
                    .frame(width: pupWidth * 0.82, height: max(8, floeHeight * 0.3))
                    .blur(radius: 5)
                    .position(x: floeX, y: floeY + pupSink - 5)
                Image(nsImage: image).resizable().interpolation(.high)
                    .frame(width: pupWidth, height: pupHeight)
                    .position(x: floeX, y: floeY + pupSink - pupHeight / 2)
                    .accessibilityLabel("The seal pup")
            }
        }
        .frame(width: 1280, height: 800)
        .allowsHitTesting(false)
    }
}

// MARK: - Controls

/// The one capsule: search, ask, start, pause, stop. Real Liquid Glass.
struct GlassCapsule<Content: View>: View {
    var width: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 12) { content() }
            .frame(width: width, height: 60)
            .glassEffect(.regular.interactive(), in: Capsule())
    }
}

/// The main action. Lime is kept for this and for status, nowhere else.
struct PrimaryButton: View {
    var title: String
    var symbol: String?
    @Environment(\.palette) private var p

    var body: some View {
        Button {} label: {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                }
                Text(title).font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(p.onLime)
            .padding(.horizontal, 20)
            .frame(height: 44)
            .background(p.lime, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A floating glass button with a symbol and a word.
struct GlassPill: View {
    var title: String
    var symbol: String

    var body: some View {
        Button {} label: {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                Text(title).font(.system(size: 14, weight: .medium))
            }
            .padding(.horizontal, 5)
            .frame(height: 24)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
    }
}

/// A floating round glass button with one symbol.
struct GlassRound: View {
    var symbol: String
    var label: String

    var body: some View {
        Button {} label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .accessibilityLabel(label)
    }
}

/// What the pup is doing, in words. It sits on the pup's own axis, between the
/// floe and the capsule, so the ice edge can never cut through it.
struct StatusLine: View {
    var symbol: String
    var text: String
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Text(text).font(.system(size: 13, weight: .medium))
        }
        .foregroundStyle(p.secondary)
        .frame(height: 16)
    }
}

/// Two choices in one well. Drawn by hand on purpose: the system's segmented
/// picker fills its selection with the accent colour, and the only colour in
/// this design is lime, kept for the main action and for status.
struct Segmented: View {
    var options: [String]
    var selected: Int
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, title in
                Text(title)
                    .font(.system(size: 13, weight: index == selected ? .semibold : .medium))
                    .foregroundStyle(index == selected ? p.ink : p.secondary)
                    .frame(width: 88, height: 26)
                    .background {
                        if index == selected {
                            Capsule()
                                .fill(p.isDark ? Color.white.opacity(0.16) : Color.white)
                                .shadow(color: .black.opacity(p.isDark ? 0 : 0.10), radius: 2, y: 1)
                        }
                    }
            }
        }
        .padding(2)
        .background(p.well, in: Capsule())
    }
}

struct TimeChip: View {
    var time: String
    var active = false
    @Environment(\.palette) private var p

    var body: some View {
        // Active means an answer is pointing at this moment.
        let text: Color = p.isDark ? (active ? p.onLime : p.lime) : (active ? .white : p.chipText)
        let fill: Color = p.isDark ? (active ? p.lime : p.lime.opacity(0.14)) : (active ? p.chipText : p.chipFill)
        Text(time)
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(text)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(fill, in: Capsule())
    }
}

struct KeyHint: View {
    var keys: String
    @Environment(\.palette) private var p

    var body: some View {
        Text(keys)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(p.secondary)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(p.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct Avatars: View {
    @Environment(\.palette) private var p

    private func disc(_ letter: String, _ fill: Color, _ text: Color) -> some View {
        Text(letter)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(text)
            .frame(width: 24, height: 24)
            .background(fill, in: Circle())
            .overlay(Circle().strokeBorder(p.pageTop, lineWidth: 2))
    }

    var body: some View {
        HStack(spacing: -7) {
            disc("Y", p.isDark ? p.lime : p.ink, p.isDark ? p.onLime : .white).zIndex(3)
            disc("D", hex(0xBFE3EE), hex(0x0C1B22)).zIndex(2)
            disc("M", hex(0xD9F2B4), hex(0x0C1B22)).zIndex(1)
        }
    }
}

struct SectionLabel: View {
    var text: String
    @Environment(\.palette) private var p
    var body: some View {
        Text(text).font(Type.label).foregroundStyle(p.secondary)
    }
}

struct ActionRow: View {
    var text: String
    var due: String?
    var divider = true
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "circle")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(p.secondary)
                Text(text).font(Type.row).foregroundStyle(p.ink)
                Spacer(minLength: 12)
                if let due {
                    Text(due)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(p.onLime)
                        .padding(.horizontal, 11).padding(.vertical, 3)
                        .background(p.lime, in: Capsule())
                }
            }
            .frame(height: 56)
            if divider { Rectangle().fill(p.hairline).frame(height: 1) }
        }
    }
}

struct SealedLine: View {
    var markColor: Color
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 8) {
            MarkView(size: 16, color: markColor)
            Text("Sealed today at 11:28 · 28 minutes · saved on this Mac")
                .font(Type.meta).foregroundStyle(p.secondary)
        }
    }
}

struct Decision: View {
    var number: Int
    var text: String
    var time: String
    var active = false
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Image(systemName: "\(number).circle.fill")
                .font(.system(size: 19))
                .foregroundStyle(p.ink)
            VStack(alignment: .leading, spacing: 7) {
                Text(text).font(Type.body).foregroundStyle(p.soft).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                TimeChip(time: time, active: active)
            }
            Spacer(minLength: 0)
        }
    }
}

struct NextStep: View {
    var owner: String
    var text: String
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Image(systemName: "circle")
                .font(.system(size: 19, weight: .light))
                .foregroundStyle(p.secondary)
            Text("\(Text(owner).fontWeight(.semibold).foregroundStyle(p.ink)) \(text)")
                .foregroundStyle(p.soft)
                .font(Type.body).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

