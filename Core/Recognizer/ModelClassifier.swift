import Foundation
import CoreML
import Vision

final class ModelClassifier {
    static let inputWidth = 480
    static let inputHeight = 540

    private let model: VNCoreMLModel?

    init(bundle: Bundle = .main) {
        let candidates = [
            bundle.url(forResource: "XQBoard", withExtension: "mlmodelc"),
            bundle.url(forResource: "XQBoard", withExtension: "mlpackage")
        ].compactMap { $0 }

        var loaded: VNCoreMLModel?
        for url in candidates {
            if let ml = try? MLModel(contentsOf: url),
               let vision = try? VNCoreMLModel(for: ml) {
                loaded = vision
                break
            }
        }
        model = loaded
    }

    var isAvailable: Bool { model != nil }

    func predict(_ image: CGImage) -> String? {
        guard let model else { return nil }
        var labels: [Int]?

        let request = VNCoreMLRequest(model: model) { request, _ in
            guard let observation = request.results?.first as? VNCoreMLFeatureValueObservation,
                  let array = observation.featureValue.multiArrayValue else { return }
            labels = Self.decode(array)
        }
        request.imageCropAndScaleOption = .scaleFill

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let labels else { return nil }
        return Self.fen(from: labels)
    }

    private static func decode(_ array: MLMultiArray) -> [Int] {
        let cells = 90
        let classes = 15
        var out = [Int](repeating: 0, count: cells)

        for i in 0..<cells {
            var bestIndex = 0
            var bestValue = -Double.infinity
            for c in 0..<classes {
                let index = [NSNumber(value: i), NSNumber(value: c)]
                let value = array[index].doubleValue
                if value > bestValue {
                    bestValue = value
                    bestIndex = c
                }
            }
            out[i] = bestIndex
        }
        return out
    }

    private static func fen(from labels: [Int]) -> String {
        var rows: [String] = []
        for row in 0..<10 {
            var line = ""
            var empty = 0
            for col in 0..<9 {
                let label = labels[row * 9 + col]
                if label == 0 {
                    empty += 1
                    continue
                }
                if empty > 0 { line += "\(empty)"; empty = 0 }

                let kindIndex = (label - 1) % 7
                guard let kind = PieceKind(rawValue: kindIndex) else { return "" }
                let ch = kind.fenChar
                line.append(label <= 7 ? Character(String(ch).uppercased()) : ch)
            }
            if empty > 0 { line += "\(empty)" }
            rows.append(line)
        }
        return rows.joined(separator: "/") + " w - - 0 1"
    }
}
