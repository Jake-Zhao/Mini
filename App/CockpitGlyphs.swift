import CoreText
import SwiftUI
import UIKit

/// Rasterize the approved cockpit typeface once. Speed and gear share its font metrics and tiles.
@MainActor
struct CockpitGlyphRun: View {
    let text: String
    let style: CockpitGlyphStyle
    var isSpeed = false

    static func isInstalled(_ style: CockpitGlyphStyle) -> Bool {
        let name = style.postScriptName
        return UIFont(name: name, size: 12)?.fontName == name
    }

    var body: some View {
        if let atlas = CockpitGlyphAtlas.forStyle(style) {
            Canvas(colorMode: .linear) { context, size in
                atlas.draw(text, context: context, size: size, reservingSpeedWidth: isSpeed)
            }
        } else {
            // A font loading failure must not turn a real value into a missing reading.
            GeometryReader { box in
                Text(verbatim: text).font(.system(size: max(1, box.size.height * 0.8), weight: .semibold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

@MainActor
private final class CockpitGlyphAtlas {
    private static let side = 480
    private static let cap: CGFloat = 384
    private static let pad: CGFloat = 8
    private static let cache: NSCache<NSString, CockpitGlyphAtlas> = {
        let cache = NSCache<NSString, CockpitGlyphAtlas>()
        cache.countLimit = 2
        return cache
    }()

    private let tiles: [Character: CGImage]
    private let speedWidth: CGFloat
    private let lineHeight: CGFloat

    static func forStyle(_ style: CockpitGlyphStyle) -> CockpitGlyphAtlas? {
        let key = style.rawValue as NSString
        if let atlas = cache.object(forKey: key) { return atlas }
        guard let atlas = CockpitGlyphAtlas(style: style) else { return nil }
        cache.setObject(atlas, forKey: key)
        return atlas
    }

    private init?(style: CockpitGlyphStyle) {
        let name = style.postScriptName
        let font = CTFontCreateWithName(name as CFString, 420, nil)
        guard CTFontCopyPostScriptName(font) as String == name else { return nil }
        let alphabet = Array("0123456789DPNR-")
        let width = Self.side * 4
        let height = ((alphabet.count + 3) / 4) * Self.side
        guard let space = CGColorSpace(name: CGColorSpace.linearSRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }

        var regions: [Character: CGRect] = [:]
        for (index, character) in alphabet.enumerated() {
            let origin = CGPoint(x: (index % 4) * Self.side, y: (index / 4) * Self.side)
            guard let region = Self.paintFont(character, at: origin, font: font, context: context),
                  region.width <= CGFloat(Self.side), region.height <= CGFloat(Self.side) else { return nil }
            regions[character] = region
        }
        guard let sheet = context.makeImage() else { return nil }
        tiles = regions.compactMapValues { sheet.cropping(to: $0) }
        guard tiles.count == alphabet.count else { return nil }
        let widestDigit = alphabet.prefix(10).compactMap { regions[$0]?.width }.max() ?? Self.cap
        speedWidth = 3 * widestDigit
        lineHeight = regions.values.map(\.height).max() ?? (Self.cap + 2 * Self.pad)
    }

    func draw(_ text: String, context: GraphicsContext, size: CGSize, reservingSpeedWidth: Bool) {
        let images = text.compactMap { tiles[$0] }
        guard !images.isEmpty, images.count == text.count else { return }
        let width = images.reduce(CGFloat.zero) { $0 + CGFloat($1.width) }
        let targetWidth = reservingSpeedWidth ? max(speedWidth, width) : width
        let scale = min(size.width / targetWidth, size.height / lineHeight)
        guard scale > 0 else { return }
        var x = (size.width - width * scale) / 2
        for image in images {
            let w = CGFloat(image.width) * scale
            let h = CGFloat(image.height) * scale
            let rect = CGRect(x: x, y: (size.height - h) / 2, width: w, height: h)
            context.draw(Image(decorative: image, scale: 1, orientation: .up), in: rect)
            // rect is already in display points; its right edge starts the next tile.
            x = rect.maxX
        }
    }

    private static func paintFont(_ character: Character, at origin: CGPoint, font: CTFont, context: CGContext) -> CGRect? {
        let text = NSAttributedString(string: String(character), attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): UIColor(red: 0.956, green: 0.969, blue: 0.941, alpha: 1).cgColor,
        ])
        let line = CTLineCreateWithAttributedString(text)
        let ink = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        guard !ink.isEmpty else { return nil }
        let scale = cap / CTFontGetCapHeight(font)
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) * scale
        let width = ceil(max(advance, ink.width * scale)) + 2 * pad
        let height = ceil(ink.height * scale) + 2 * pad
        context.saveGState()
        context.translateBy(x: origin.x + (width - ink.width * scale) / 2 - ink.minX * scale,
                            y: origin.y + pad + ink.maxY * scale)
        context.scaleBy(x: scale, y: -scale)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
        return CGRect(origin: origin, size: CGSize(width: width, height: height))
    }
}
