# 象棋陪练 XQAssist

iOS 端中国象棋辅助，自签可用。链路：`ReplayKit 全局录屏 → 棋盘识别 → FEN → 引擎 → 中文着法播报/通知`。

## 目录

```text
xq-assist/
├─ App/                 主 App：广播入口、教练、语音、保活
├─ Broadcast/           ReplayKit 广播扩展：取帧、识别、出建议
├─ Core/Chess/          规则 + 走法生成 + 评估 + alpha-beta + 中文记法
├─ Core/Recognizer/     Vision 找盘 + 透视校正 + 字形模板匹配
├─ Core/Bridge/         App Group 读写、Darwin 通知、本地通知、静音音频
├─ Models/              合成数据生成 + 训练 + CoreML 导出
├─ .check/              规则与搜索自检脚本（Node）
├─ scripts/build.sh     一键生成工程 + Archive + 导出 ipa
├─ project.yml          XcodeGen 工程描述
└─ README.md
```

## 一、生成工程

```bash
brew install xcodegen
cd xq-assist
xcodegen generate
open XQAssist.xcodeproj
```

Xcode 里选中 `XQAssist` target → Signing & Capabilities：

- Team 选你的 Apple ID
- Bundle Identifier 改成你自己的唯一值（如 `com.你的名字.xqassist`）
- 同时把 `XQBroadcast` 的 Bundle ID 改成 `<主ID>.broadcast`

`Broadcast/Info.plist` 里 `NSExtensionPrincipalClass` 用的是 `$(PRODUCT_MODULE_NAME).SampleHandler`，模块名默认跟随 target 名 `XQBroadcast`，不用手改。

## 二、两种部署档位

| 档位 | 需要 | 数据通道 | 建议输出 |
| :--- | :--- | :--- | :--- |
| 🅰️ 免费自签 | 免费 Apple ID | 无 App Group，扩展自己算 | 本地通知横幅 |
| 🅱️ 付费账号 | $99 开发者 | App Group 共享 FEN + Darwin 通知 | 主 App 语音播报 + 界面留档 |

免费账号不支持 App Groups capability，签名时会报 `Provisioning profile doesn't support the App Groups`。处理方式：

1. 打开 `App/XQAssist.entitlements` 与 `Broadcast/XQBroadcast.entitlements`，把 `com.apple.security.application-groups` 整段删掉，留空 dict
2. `project.yml` 里把两个 `CODE_SIGN_ENTITLEMENTS` 行删掉
3. 重新 `xcodegen generate`

代码已做降级：`SharedStore.container == nil` 时，扩展直接本地算 + 发通知，主 App 只作为启动器。

## 三、自签

真机部署三条路线（Xcode 直连 / GitHub Actions + Sideloadly / 全能签）+ 报错对照表 + 首次自检顺序，全在 `docs/DEVICE_DEPLOY.md`。

企业证书走完整档位，见 `docs/DEVICE_DEPLOY.md` 路线 D：App Group 打通后，扩展写 FEN、主 App 语音播报，不再降级为通知。

entitlements 模板放在 `docs/entitlements/`：`group.plist` 用于支持 App Group 的证书，`nogroup.plist` 用于免费签名。全能签路线不用替换这两个文件，App Group 由签名描述文件决定，代码会自动降级。

```text
1. Xcode 连真机，Product > Archive
2. Distribute App > Development > Export 出 .ipa
3. Sideloadly 拖入 ipa，用 Apple ID 签名，安装
4. 手机 设置 > 通用 > VPN与设备管理 > 信任证书
5. 设置 > 隐私与安全 > 开发者模式 打开（iOS 16+）
```

免费账号 7 天重签一次，Sideloadly 有自动重签时间提示。

命令行打包：

```bash
TEAM_ID=你的团队ID ./scripts/build.sh
# 产物: build/ipa/
```

## 四、使用

```text
1. 打开象棋 App，进入对局
2. 呼出控制中心，长按录屏圆点
3. 选中「象棋陪练广播」→ 开始直播
4. 回到棋局，每步局面变化会出通知/播报
5. 结束时控制中心点红点停止
```

主 App 的「广播」区有系统播放入口按钮，点它也能拉起选择面板。

## 五、识别校准

实机调试先走主 App 的「调试：手动 FEN 分析」页：贴一个局面进去，直接看引擎给出的着法、分数、深度和耗时，这一步不依赖广播，验证的是规则层和搜索层。

或直接在电脑上跑等价自检：

```bash
node .check/rules_check.js     # 开局 44 步、炮二平五、马八进七
node .check/engine_check.js    # 吃子命中、24 步自对弈零非法
node .check/perft_check.js     # perft 44 / 1920 / 79666
```

主 App 调试页还有「跑 perft(1…3)」按钮，真机上直接核对 Swift 实现是否与标准节点数一致，不用连电脑。

默认走字形模板匹配（无模型依赖）。实机跑之前先确认三件事：

1. **盘面朝向**：代码默认红方在下。红方在上时，`BoardRecognizer.assemble` 会自动翻转一次再校验。
2. **透视方向**：`CIPerspectiveTransform` 在个别机型上四角顺序会反，`tryBoards` 里已带 `flip` 重试；仍不中就把 `warp` 的四个 `inputTopLeft/TopRight/BottomRight/BottomLeft` 交换顺序。
3. **字体**：`GlyphMatcher` 预置了楷体/黑体/系统粗体四套模板，目标 App 用的是艺术字体时匹配分数会掉。补法是把该字体文件加进 `FONT_CANDIDATES` 对应位置，或在 `build()` 里加 `UIFont(name: "目标字体", size: 27)`。

扩展里做了两帧一致性投票：同一 FEN 连续出现 2 帧才上报，单帧误识别不会触发播报。代价是约 0.4s 延迟（5fps 采样）。

判定阈值集中在两处，好调：

```swift
GlyphMatcher.threshold = 0.33     // 字形匹配下限，低 → 更敏感但误判多
BoardRecognizer: dark / total > 0.14      // 有子判定
                 redHit / total > 0.035    // 红方判定
```

## 六、升级到模型识别

模板法够跑通，但复杂背景/遮挡下不稳。模型路线：

```bash
pip install torch torchvision coremltools pillow numpy

cd Models
python gen_synthetic.py --count 50000 --out dataset
python train_grid.py --data dataset --epochs 15 --out xq_board.pt
python export_coreml.py --weights xq_board.pt --out XQBoard.mlpackage
```

把 `XQBoard.mlpackage` 拖进 `XQBroadcast` target，然后在 `BoardRecognizer.classify` 前加一层模型推理（一次前向出 90×15 logits，比逐格匹配快得多），模板法留作兜底。

`Core/Recognizer/ModelClassifier.swift` 已经接好：bundle 里存在 `XQBoard.mlmodelc` 时，`BoardRecognizer` 会先把棋盘透成 `480×540` 喂模型，校验不过再退回模板法。模型输入尺寸与 `gen_synthetic.py` 的输出一致。

合成数据已经是 480×540 与模型的输入尺寸对齐，透视、亮度、模糊、噪声都在生成器里做了随机化。

## 七、引擎强度

`Core/Chess/Search.swift` 是纯 Swift alpha-beta：

- 迭代加深 + 置换表 + MVV-LVA 排序 + 静态搜索
- 扩展里 `maxDepth: 5, timeLimit: 1.2`（内存与 CPU 都吃得住）
- 主 App 里 `maxDepth: 7, timeLimit: 2.0`

想吃满强度可以换 Pikafish NNUE：

```bash
git clone https://github.com/official-pikafish/Pikafish.git
cd Pikafish/src
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
make -j8 build ARCH=arm64 COMP=clang \
  CC="clang -arch arm64 -isysroot $SDK -miphoneos-version-min=14.0" \
  CXX="clang++ -arch arm64 -isysroot $SDK -miphoneos-version-min=14.0"
```

编成静态库后把 UCI 读写改成字符串管道（`std::cin`/`std::cout` 换内存流），`ChineseNotation.render` 直接复用，不需要改。

## 八、已知限制

- 广播扩展可用内存约 50MB，所以模型和引擎都压在扩展里跑，帧率节流到约 5fps
- 广播扩展不能稳定输出扬声器音频，免费档用本地通知代替语音
- 主 App 后台保活靠静音音频循环，付费档才用得到（免费档主 App 被挂起也没关系，扩展独立工作）
- 识别依赖棋盘在画面中完整可见、四边形可检出；棋盘被 UI 大面积遮挡时不出结果
- `pikafish` 交叉编译与 `CIPerspectiveTransform` 四角顺序均需实机验证，本仓库未在真机编译验证
- 评估函数只做子力 + 位置 + 将机动性，强度约业余 3–4 级；双车杀这类短杀能命中（depth 4 内），复杂中局不如 Pikafish
