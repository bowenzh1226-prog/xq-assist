import SwiftUI
import ReplayKit

struct ContentView: View {
    @ObservedObject var coach: Coach

    var body: some View {
        NavigationStack {
            Form {
                Section("广播") {
                    BroadcastPickerView()
                        .frame(height: 64)
                    Text("控制中心长按录屏圆点 → 选中 XQAssist → 开始直播")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("状态") {
                    LabeledContent("运行", value: coach.status)
                    if !coach.lastFEN.isEmpty {
                        Text(coach.lastFEN)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }

                Section("建议") {
                    Text(coach.lastSuggestion.isEmpty ? "等待棋盘变化…" : coach.lastSuggestion)
                        .font(.title2.weight(.semibold))
                }

                Section("使用") {
                    Text("打开象棋 App 对局 → 启动广播 → 每步局面变化会语音播报推荐着法。")
                        .font(.footnote)
                    NavigationLink("调试：手动 FEN 分析") {
                        DiagnosticsView(coach: coach)
                    }
                }
            }
            .navigationTitle("象棋陪练")
        }
    }
}

struct BroadcastPickerView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        let host = UIViewController()
        host.view.backgroundColor = .clear

        let picker = RPSystemBroadcastPickerView(
            frame: CGRect(x: 0, y: 0, width: 220, height: 52)
        )
        picker.preferredExtension = Self.installedBroadcastExtensionID()
        picker.showsMicrophoneButton = false
        picker.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.addSubview(picker)

        return host
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    static func installedBroadcastExtensionID() -> String? {
        guard let url = Bundle.main.builtInPlugInsURL,
              let items = try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil
              ) else { return nil }

        for item in items where item.pathExtension == "appex" {
            if let bundle = Bundle(url: item), let identifier = bundle.bundleIdentifier {
                return identifier
            }
        }
        return nil
    }
}
