import MetalKit
import SwiftUI

/// Any text as a one-channel picture: 1 inside the letters, 0 outside. The glass shader samples it.
@MainActor
struct TextMask {
    let texture: MTLTexture
    /// Half of the block's size, as a part of the screen.
    let halfSize: SIMD2<Float>

    init?(_ text: String, screen: SIMD2<Int>, device: MTLDevice) {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty, screen.x > 0, screen.y > 0 else { return nil }
        let room = CGSize(width: Double(screen.x) * 0.84, height: Double(screen.y) * 0.62)

        // The number of lines that allows the largest letters.
        var best: (lines: [CTLine], scale: CGFloat)?
        for count in 1...min(words.count, 5) {
            let lines = Self.wrap(words, into: count).map(Self.line)
            let width = lines.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max()!
            let scale = min(room.width / width, room.height / (Double(lines.count) * Self.lineHeight), Double(screen.y) * 0.34 / Self.fontSize)
            if scale > best?.scale ?? 0 { best = (lines, scale) }
        }
        guard let (lines, scale) = best else { return nil }

        let widths = lines.map { CTLineGetTypographicBounds($0, nil, nil, nil) }
        let width = min(Int((widths.max()! + 24) * scale), 8192), height = min(Int((Double(lines.count) * Self.lineHeight + 24) * scale), 8192)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        for (row, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: (Double(width) / scale - widths[row]) / 2,
                                           y: 12 + Double(lines.count - 1 - row) * Self.lineHeight + Self.lineHeight * 0.27)
            CTLineDraw(line, context)
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        guard let data = context.data, let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: width)
        self.texture = texture
        halfSize = SIMD2(Float(width) / Float(screen.x), Float(height) / Float(screen.y)) / 2
    }

    private static let fontSize = 100.0
    private static let lineHeight = 108.0

    private static func line(_ text: String) -> CTLine {
        #if os(macOS)
        let base = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: fontSize) } ?? base
        #else
        let base = UIFont.systemFont(ofSize: fontSize, weight: .bold)
        let font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: fontSize) } ?? base
        #endif
        let white = CGColor(gray: 1, alpha: 1)
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
        ]))
    }

    /// Splits the words into lines of about the same length.
    private static func wrap(_ words: [String], into count: Int) -> [String] {
        let goal = Double(words.reduce(0) { $0 + $1.count + 1 }) / Double(count)
        var lines = [""], used = 0.0
        for word in words {
            if !lines.last!.isEmpty, lines.count < count, used + Double(word.count) / 2 > goal * Double(lines.count) { lines.append("") }
            lines[lines.count - 1] += (lines.last!.isEmpty ? "" : " ") + word
            used += Double(word.count + 1)
        }
        return lines
    }
}
