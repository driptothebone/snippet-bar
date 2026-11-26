import AppKit
import SwiftUI
import TicToolsTheme

/// The menu-bar icon images (`MenuBarIconStyle` picks one). No animation.
///
/// Retro: the pixel clipboard from the app icon artwork, just the glyph,
/// without the TV. The suite menu-bar standard uses the full
/// 16×16 sprite at one sprite pixel per point, inset one point into the
/// 18-point cell, so its ink is 14 points tall and centred, the same box as
/// Voice Hub's microphone, Services Hub's server stack and Visualizer's blob.
/// 1x draws each sprite pixel as 1 device pixel, 2x as 2×2, so nothing is
/// resampled. (The earlier 8×8 sprite at 2 px per cell read too thick.)
/// Coloured: the sprite's own greens. Off: a template (the dark cut-outs
/// become holes) that the menu bar tints for a light or dark bar.
///
/// Standard: today's `</>` text, as a template glyph in the menu bar's font.
/// The menu-bar item's label. It reads the theme and the "Colour menu-bar
/// icon" switch itself, so flipping either redraws the icon at once (an
/// App-level value only redraws when the App body happens to run again).
struct MenuBarIconLabel: View {
    @AppStorage(VisualTheme.defaultsKey) private var theme: VisualTheme = .defaultTheme
    @AppStorage(MenuBarIconStyle.colouredDefaultsKey) private var coloured = MenuBarIconStyle.colouredDefault

    var body: some View {
        Image(nsImage: MenuBarIconImage.image(for: MenuBarIconStyle(theme: theme, coloured: coloured)))
            .accessibilityLabel("Snippet Bar")
    }
}

@MainActor
enum MenuBarIconImage {
    static let pointSize = 18
    private static var cache: [String: NSImage] = [:]

    static func image(for style: MenuBarIconStyle) -> NSImage {
        switch style.artwork {
        case .pixelClipboard: clipboard(coloured: style.usesColour)
        case .codeGlyph: codeGlyph()
        }
    }

    static func clipboard(coloured: Bool) -> NSImage {
        let key = coloured ? "clipboard-colour" : "clipboard-template"
        if let cached = cache[key] { return cached }
        let image = NSImage(size: NSSize(width: pointSize, height: pointSize))
        for scale in [1, 2] {
            if let rep = clipboardBitmap(scale: scale, coloured: coloured) { image.addRepresentation(rep) }
        }
        image.isTemplate = !coloured
        image.accessibilityDescription = "Snippet Bar"
        cache[key] = image
        return image
    }

    /// The lit cells of the drawing for one scale: (x, y) in device pixels from
    /// the top-left, the side of a cell, and its colour (nil = the template ink).
    static func clipboardCells(scale: Int) -> [(x: Int, y: Int, side: Int, key: Character, shade: RetroTitlePixels.Shade)] {
        let cell = scale
        return TicToolsLogo.clipboard.cells().map { c in
            ((c.x + 1) * cell, (c.y + 1) * cell, cell, c.key, c.shade)
        }
    }

    private static func clipboardBitmap(scale: Int, coloured: Bool) -> NSBitmapImageRep? {
        let pixels = pointSize * scale
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: pointSize, height: pointSize)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .none
        context.shouldAntialias = false
        let cg = context.cgContext
        // Device pixels, origin top-left.
        cg.scaleBy(x: 1 / CGFloat(scale), y: 1 / CGFloat(scale))
        cg.translateBy(x: 0, y: CGFloat(pixels))
        cg.scaleBy(x: 1, y: -1)
        for cell in clipboardCells(scale: scale) {
            // A template drops the near-black cut-outs, so they stay holes.
            if !coloured && cell.key == "E" { continue }
            let color = coloured ? NSColor(cell.shade.color) : NSColor.black
            cg.setFillColor(color.cgColor)
            cg.fill(CGRect(x: cell.x, y: cell.y, width: cell.side, height: cell.side))
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// `</>` in the menu bar's own font, as a vector template (crisp at every scale).
    static func codeGlyph() -> NSImage {
        if let cached = cache["code"] { return cached }
        let text = NSAttributedString(string: "</>", attributes: [.font: NSFont.menuBarFont(ofSize: 0), .foregroundColor: NSColor.black])
        let textSize = text.size()
        let size = NSSize(width: ceil(textSize.width) + 2, height: CGFloat(pointSize))
        let image = NSImage(size: size, flipped: false) { rect in
            text.draw(at: NSPoint(x: (rect.width - textSize.width) / 2, y: (rect.height - textSize.height) / 2))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Snippet Bar"
        cache["code"] = image
        return image
    }
}
