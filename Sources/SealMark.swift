import SwiftUI

/// The flat mark: the live seal's face in one color, for the places too small
/// for fur. A dome with the eyes, nose and whiskers cut through it, so fill it
/// even-odd. The 240-unit grid is that of `Brand/plush/mark-mono.svg`; change
/// both together.
struct SealMark: Shape {
    func path(in rect: CGRect) -> Path {
        // Fitted to the dome, not to the grid's margin around it.
        let dome = CGRect(x: 19, y: 20, width: 202, height: 196)
        let scale = min(rect.width / dome.width, rect.height / dome.height)
        return Path(Self.face).applying(
            CGAffineTransform(translationX: rect.midX, y: rect.midY)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -dome.midX, y: -dome.midY))
    }

    private static let face: CGPath = {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        let p = CGMutablePath()
        p.move(to: at(120, 20))
        p.addCurve(to: at(217, 140), control1: at(180, 20), control2: at(210, 78))
        p.addCurve(to: at(184, 216), control1: at(221, 176), control2: at(220, 216))
        p.addLine(to: at(56, 216))
        p.addCurve(to: at(23, 140), control1: at(20, 216), control2: at(19, 176))
        p.addCurve(to: at(120, 20), control1: at(30, 78), control2: at(60, 20))
        p.closeSubpath()
        for x: CGFloat in [68, 172] {
            p.addEllipse(in: CGRect(x: x - 13, y: 97, width: 26, height: 26))
        }
        // Two lobes and a dip between them. A plain triangle reads as a cat.
        p.move(to: at(94, 140))
        p.addCurve(to: at(110, 126), control1: at(94, 130), control2: at(103, 126))
        p.addCurve(to: at(120, 130), control1: at(116, 126), control2: at(118, 130))
        p.addCurve(to: at(130, 126), control1: at(122, 130), control2: at(124, 126))
        p.addCurve(to: at(146, 140), control1: at(137, 126), control2: at(146, 130))
        p.addCurve(to: at(120, 162), control1: at(146, 152), control2: at(128, 162))
        p.addCurve(to: at(94, 140), control1: at(112, 162), control2: at(94, 152))
        p.closeSubpath()
        // Whiskers droop. Pointing up, they read as a cat's too.
        let whiskers = CGMutablePath()
        for (from, to) in [(at(82, 146.5), at(54, 150.5)), (at(86, 162), at(64, 174))] {
            whiskers.move(to: from)
            whiskers.addLine(to: to)
            whiskers.move(to: at(240 - from.x, from.y))
            whiskers.addLine(to: at(240 - to.x, to.y))
        }
        p.addPath(whiskers.copy(strokingWithWidth: 9, lineCap: .round, lineJoin: .round, miterLimit: 10))
        return p
    }()

    /// The mark for the menu bar, which colors it itself.
    static let menuBar: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(SealMark().path(in: rect.insetBy(dx: 1, dy: 1)).cgPath)
            context.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Seal"
        return image
    }()
}
