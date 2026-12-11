import Foundation
import AVFoundation

final class Coach: ObservableObject {
    @Published var status = "待启动"
    @Published var lastFEN = ""
    @Published var lastSuggestion = ""

    private let engine = SearchEngine()
    private let synthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    private var observer: NSObjectProtocol?
    private var busy = false
    private var started = false

    func start() {
        guard !started else { return }
        started = true

        activateBackgroundAudio()
        DarwinNotify.start()

        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: .xqNewFEN, object: nil, queue: .main
            ) { [weak self] _ in
                self?.pullLatest()
            }
        }
        status = SharedStore.container == nil ? "主站模式（无 App Group，扩展自己算）" : "监听中"
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func activateBackgroundAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers, .duckOthers])
        try? session.setActive(true)

        guard let url = SilentAudio.makeWav() else { return }
        audioPlayer = try? AVAudioPlayer(contentsOf: url)
        audioPlayer?.numberOfLoops = -1
        audioPlayer?.volume = 0
        audioPlayer?.play()
    }

    private func pullLatest() {
        guard !busy else { return }
        guard let fen = SharedStore.readFEN(), fen != lastFEN else { return }
        lastFEN = fen
        status = "拿到新局面"

        guard let board = Board.fromFEN(fen) else {
            status = "FEN 解析失败"
            return
        }

        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = self.engine.bestMove(board, maxDepth: 7, timeLimit: 2.0)
            DispatchQueue.main.async {
                defer { self.busy = false }
                guard let result else { self.status = "无合法走法"; return }
                let text = ChineseNotation.render(result.move, board)
                self.lastSuggestion = "\(text)   [\(result.move.iccs) · 深度 \(result.depth)]"
                self.status = "分析完成 · \(result.nodes) 节点"
                self.speak(text)
            }
        }
    }

    func speak(_ text: String) {
        guard !text.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = 0.52
        synthesizer.speak(utterance)
    }
}
