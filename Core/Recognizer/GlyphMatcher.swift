import Foundation
import UIKit

enum GlyphMatcher {
    static let side = 36
    static let threshold: Double = 0.33

    static func build() -> [(kind: PieceKind, side: Side, bits: [UInt8])] {
        let fonts: [UIFont] = [
            UIFont(name: "STKaiti-Bold", size: 27),
            UIFont(name: "Kaiti SC", size: 27),
            UIFont(name: "Heiti SC", size: 27),
            UIFont.systemFont(ofSize: 27, weight: .bold)
        ].compactMap { $0 }

        var out: [(PieceKind, Side, [UInt8])] = []
        for kind in PieceKind.allCases {
            for side in [Side.red, Side.black] {
                let glyph = kind.name(side)
                for font in fonts {
                    let bits = render(glyph, font)
                    if !bits.isEmpty { out.append((kind, side, bits)) }
                }
            }
        }
        return out
    }

    static func render(_ text: String, _ font: UIFont) -> [UInt8] {
        let s = CGFloat(side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: s, height: s), format: format)
        let image = renderer.image { ctx in
            ctx.cgContext.setFillColor(UIColor.black.cgColor)
            ctx.cgContext.fill(CGRect(x: 0, y: 0, width: s, height: s))

            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor.white
            ]
            let str = NSAttributedString(string: text, attributes: attrs)
            let bounds = str.boundingRect(
                with: CGSize(width: s, height: s),
                options: [.usesLineFragmentOrigin],
                context: nil
            )
            str.draw(in: CGRect(
                x: (s - bounds.width) / 2,
                y: (s - bounds.height) / 2,
                width: bounds.width,
                height: bounds.height
            ))
        }
        return bits(from: image)
    }

    static func bits(from image: UIImage) -> [UInt8] {
        guard let cg = image.cgImage else { return [] }
        var gray = [UInt8](repeating: 0, count: side * side)
        gray.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: side, height: side,
                bitsPerComponent: 8, bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return gray.map { $0 > 110 ? 1 : 0 }
    }

    static func score(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var inter = 0
        var union = 0
        for i in 0..<a.count {
            let x = a[i] == 1
            let y = b[i] == 1
            if x && y { inter += 1 }
            if x || y { union += 1 }
        }
        return union == 0 ? 0 : Double(inter) / Double(union)
    }
}
