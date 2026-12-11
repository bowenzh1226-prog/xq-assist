import SwiftUI

struct DiagnosticsView: View {
    @ObservedObject var coach: Coach
    @State private var fen = Board.startFEN
    @State private var output = "—"
    @State private var running = false
    @State private var cost = ""
    @State private var perftOutput = "—"

    var body: some View {
        Form {
            Section("局面 FEN") {
                TextField("FEN", text: $fen, axis: .vertical)
                    .font(.caption.monospaced())
                    .lineLimit(3, reservesSpace: true)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                HStack {
                    Button("分析") { analyze() }
                        .disabled(running)
                    Button("恢复开局") {
                        fen = Board.startFEN
                        output = "—"
                        cost = ""
                    }
                }
            }

            Section("结果") {
                Text(output)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                Text(cost)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
            }

            Section("走法自检") {
                Button("跑 perft(1…3)") { runPerft() }
                    .disabled(running)
                Text(perftOutput)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            }

            Section("说明") {
                Text("这里手动喂局面验证走法生成、搜索与中文记法，不依赖广播扩展。")
                    .font(.footnote)
                Text("默认深度 7、时限 2.5s，与主 App 教练一致。")
                    .font(.footnote)
            }

            Section("语音链路") {
                Button("测试播报「炮二平五」") {
                    coach.speak("炮二平五")
                }
                Text("锁屏或切到别的 App 时点，仍能听到声音才算后台保活通过。")
                    .font(.footnote)
            }
        }
        .navigationTitle("调试")
    }

    private func analyze() {
        guard let board = Board.fromFEN(fen) else {
            output = "FEN 解析失败"
            cost = ""
            return
        }
        running = true
        output = "分析中…"
        cost = ""

        let engine = SearchEngine()
        DispatchQueue.global(qos: .userInitiated).async {
            let started = Date()
            let result = engine.bestMove(board, maxDepth: 7, timeLimit: 2.5)
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)

            DispatchQueue.main.async {
                running = false
                guard let result else {
                    output = "无合法着法"
                    return
                }
                let text = ChineseNotation.render(result.move, board)
                output = "\(text)\n\(result.move.iccs)"
                cost = "分数 \(result.score) · 深度 \(result.depth) · \(result.nodes) 节点 · \(elapsed) ms"
            }
        }
    }

    private func runPerft() {
        running = true
        perftOutput = "计算中…"

        DispatchQueue.global(qos: .userInitiated).async {
            let result = Perft.run(maxDepth: 3)
            DispatchQueue.main.async {
                running = false
                guard result.values.count == 3 else {
                    perftOutput = "初始局面解析失败"
                    return
                }
                let text = "d1 \(result.values[0]) · d2 \(result.values[1]) · d3 \(result.values[2])"
                let expect = "期望 44 / 1920 / 79666"
                perftOutput = "\(text)\n\(expect)\n\(result.ok ? "✅ 一致" : "❌ 不一致") · \(result.milliseconds) ms"
            }
        }
    }
}
