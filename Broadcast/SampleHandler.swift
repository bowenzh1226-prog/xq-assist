import ReplayKit

final class SampleHandler: RPBroadcastSampleHandler {
    private let recognizer = BoardRecognizer()
    private let engine = SearchEngine()

    private var tick = 0
    private var lastFEN = ""
    private var lastPush = Date.distantPast
    private var pendingFEN = ""
    private var pendingFrames = 0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        lastFEN = ""
        pendingFEN = ""
        pendingFrames = 0
    }

    override func broadcastFinished() {
        lastFEN = ""
        pendingFEN = ""
        pendingFrames = 0
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }

        tick += 1
        guard tick % 5 == 0 else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        autoreleasepool {
            guard let fen = recognizer.recognize(pixelBuffer) else {
                pendingFrames = 0
                return
            }

            if fen == pendingFEN {
                pendingFrames += 1
            } else {
                pendingFEN = fen
                pendingFrames = 1
            }
            guard pendingFrames >= 2 else { return }

            guard fen != lastFEN else { return }
            guard Date().timeIntervalSince(lastPush) > 1.5 else { return }
            guard let board = Board.fromFEN(fen) else { return }
            guard let result = engine.bestMove(board, maxDepth: 5, timeLimit: 1.2) else { return }

            lastFEN = fen
            lastPush = Date()

            let text = ChineseNotation.render(result.move, board)

            if SharedStore.container != nil {
                SharedStore.writeFEN(fen)
                DarwinNotify.post()
            }
            LocalAlert.push(title: "建议 \(text)", body: "\(result.move.iccs) · 深度 \(result.depth)")
        }
    }
}
