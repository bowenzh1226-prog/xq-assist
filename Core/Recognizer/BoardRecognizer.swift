import Foundation
import CoreImage
import Vision
import UIKit

final class BoardRecognizer {
    private let context = CIContext()
    private let model = ModelClassifier()

    private let outWidth = 720
    private let outHeight = 800
    private let origin = 40
    private let step = 80
    private let patch = 36

    private lazy var templates = GlyphMatcher.build()
    private var lastFEN: String?
    private var missCount = 0

    func recognize(_ pixelBuffer: CVPixelBuffer) -> String? {
        let width = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
        let height = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
        let source = CIImage(cvPixelBuffer: pixelBuffer)

        let request = VNDetectRectanglesRequest()
        request.maximumObservations = 8
        request.minimumAspectRatio = 0.5
        request.maximumAspectRatio = 1.05
        request.minimumSize = 0.25
        request.minimumConfidence = 0.35
        request.quadratureTolerance = 30

        let handler = VNImageRequestHandler(ciImage: source, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let results = request.results, !results.isEmpty else {
            missCount += 1
            return nil
        }

        let sorted = results.sorted { lhs, rhs in
            area(lhs, width, height) > area(rhs, width, height)
        }

        for candidate in sorted.prefix(4) {
            let quad = [
                point(candidate.topLeft, width, height),
                point(candidate.topRight, width, height),
                point(candidate.bottomRight, width, height),
                point(candidate.bottomLeft, width, height)
            ]

            let variants: [[CGPoint]] = [
                quad,
                [quad[3], quad[2], quad[1], quad[0]],
                [quad[2], quad[3], quad[0], quad[1]]
            ]

            for use in variants {
                if model.isAvailable,
                   let small = warp(source, quad: use, width: ModelClassifier.inputWidth, height: ModelClassifier.inputHeight),
                   let fen = model.predict(small),
                   isPlausible(fen) {
                    lastFEN = fen
                    return fen
                }

                guard let warped = warp(source, quad: use, width: outWidth, height: outHeight),
                      let pixels = readPixels(warped),
                      let fen = assemble(pixels) else { continue }
                lastFEN = fen
                return fen
            }
        }

        missCount += 1
        return nil
    }

    private func area(_ r: VNRectangleObservation, _ w: CGFloat, _ h: CGFloat) -> CGFloat {
        let p = [
            point(r.topLeft, w, h), point(r.topRight, w, h),
            point(r.bottomRight, w, h), point(r.bottomLeft, w, h)
        ]
        var sum: CGFloat = 0
        for i in 0..<4 {
            let j = (i + 1) % 4
            sum += p[i].x * p[j].y - p[j].x * p[i].y
        }
        return abs(sum) / 2
    }

    private func point(_ p: CGPoint, _ w: CGFloat, _ h: CGFloat) -> CGPoint {
        CGPoint(x: p.x * w, y: p.y * h)
    }

    private func warp(_ image: CIImage, quad: [CGPoint], width: Int, height: Int) -> CGImage? {
        guard let filter = CIFilter(name: "CIPerspectiveTransform") else { return nil }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgPoint: quad[0]), forKey: "inputTopLeft")
        filter.setValue(CIVector(cgPoint: quad[1]), forKey: "inputTopRight")
        filter.setValue(CIVector(cgPoint: quad[2]), forKey: "inputBottomRight")
        filter.setValue(CIVector(cgPoint: quad[3]), forKey: "inputBottomLeft")

        guard let output = filter.outputImage else { return nil }
        let moved = output.transformed(by: CGAffineTransform(
            translationX: -output.extent.minX,
            y: -output.extent.minY
        ))
        guard moved.extent.width > 1, moved.extent.height > 1 else { return nil }

        let scaled = moved.transformed(by: CGAffineTransform(
            scaleX: CGFloat(width) / moved.extent.width,
            y: CGFloat(height) / moved.extent.height
        ))

        return context.createCGImage(
            scaled,
            from: CGRect(x: 0, y: 0, width: width, height: height)
        )
    }

    private func readPixels(_ image: CGImage) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: outWidth * outHeight * 4)
        var ok = false
        buffer.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: outWidth, height: outHeight,
                bitsPerComponent: 8, bytesPerRow: outWidth * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.interpolationQuality = .high
            ctx.translateBy(x: 0, y: CGFloat(outHeight))
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: outWidth, height: outHeight))
            ok = true
        }
        return ok ? buffer : nil
    }

    private func assemble(_ buf: [UInt8]) -> String? {
        var grid = [[(PieceKind, Side)?]](repeating: [(PieceKind, Side)?](repeating: nil, count: 9), count: 10)

        for row in 0..<10 {
            for col in 0..<9 {
                let px = origin + col * step
                let py = origin + row * step
                grid[row][col] = classify(buf, px: px, py: py)
            }
        }

        guard let fen = fenFrom(grid) else { return nil }
        if isPlausible(fen) { return fen }

        let flipped = grid.reversed()
        if let alt = fenFrom(Array(flipped)), isPlausible(alt) { return alt }
        return nil
    }

    private func classify(_ buf: [UInt8], px: Int, py: Int) -> (PieceKind, Side)? {
        let half = patch / 2
        var lums = [Int](repeating: 0, count: patch * patch)
        var redHits = 0
        var total = 0

        for dy in 0..<patch {
            for dx in 0..<patch {
                let x = px - half + dx
                let y = py - half + dy
                guard x >= 0, x < outWidth, y >= 0, y < outHeight else { continue }
                let i = (y * outWidth + x) * 4
                let r = Int(buf[i]), g = Int(buf[i + 1]), b = Int(buf[i + 2])
                lums[dy * patch + dx] = (r * 30 + g * 59 + b * 11) / 100
                if r > 85, r - g > 35, r - b > 35 { redHits += 1 }
                total += 1
            }
        }
        guard total > 0 else { return nil }

        var border = [Int]()
        for d in 0..<patch {
            border.append(lums[d])
            border.append(lums[(patch - 1) * patch + d])
            border.append(lums[d * patch])
            border.append(lums[d * patch + patch - 1])
        }
        border.sort()
        let background = border[border.count / 2]

        var bits = [UInt8](repeating: 0, count: patch * patch)
        var dark = 0
        for i in 0..<lums.count {
            if abs(lums[i] - background) > 38 {
                bits[i] = 1
                dark += 1
            }
        }

        guard Double(dark) / Double(total) > 0.14 else { return nil }

        let isRed = Double(redHits) / Double(total) > 0.035
        let side: Side = isRed ? .red : .black

        var bestKind: PieceKind?
        var bestScore = 0.0
        for t in templates where t.side == side {
            let s = GlyphMatcher.score(bits, t.bits)
            if s > bestScore {
                bestScore = s
                bestKind = t.kind
            }
        }
        guard let kind = bestKind, bestScore > GlyphMatcher.threshold else { return nil }
        return (kind, side)
    }

    private func fenFrom(_ grid: [[(PieceKind, Side)?]]) -> String? {
        var rows: [String] = []
        for row in 0..<10 {
            var line = ""
            var empty = 0
            for col in 0..<9 {
                if let cell = grid[row][col] {
                    if empty > 0 { line += "\(empty)"; empty = 0 }
                    let ch = cell.0.fenChar
                    line.append(cell.1 == .red ? Character(String(ch).uppercased()) : ch)
                } else {
                    empty += 1
                }
            }
            if empty > 0 { line += "\(empty)" }
            rows.append(line)
        }
        let stm = inferSideToMove(grid)
        return rows.joined(separator: "/") + " \(stm) - - 0 1"
    }

    private func inferSideToMove(_ grid: [[(PieceKind, Side)?]]) -> String {
        var red = 0
        var black = 0
        for row in 0..<10 {
            for col in 0..<9 {
                switch grid[row][col]?.1 {
                case .red: red += 1
                case .black: black += 1
                default: break
                }
            }
        }
        return red > black ? "w" : "b"
    }

    private func isPlausible(_ fen: String) -> Bool {
        guard let board = Board.fromFEN(fen) else { return false }
        var red = 0, black = 0
        var kings = [0, 0]
        for y in 0...9 {
            for x in 0...8 {
                guard let p = board.piece(at: Square(x: x, y: y)) else { continue }
                if p.side == .red { red += 1 } else { black += 1 }
                if p.kind == .king { kings[p.side.rawValue] += 1 }
            }
        }
        guard red <= 16, black <= 16, kings[0] == 1, kings[1] == 1 else { return false }
        guard let redKing = board.kingSquare(.red), let blackKing = board.kingSquare(.black) else { return false }
        return redKing.y >= 7 && blackKing.y <= 2
    }
}
