# 真机部署

两条路线，按手上有无 Mac 选。

---

## 路线 A：有 Mac（Xcode 直连，7 天重签一次）

### 1. 准备

- macOS + Xcode 15 及以上
- 一根能连 iPhone 的数据线
- Apple ID 已登录 `Xcode > Settings > Accounts`

### 2. 生成工程

```bash
brew install xcodegen
cd xq-assist
xcodegen generate
open XQAssist.xcodeproj
```

### 3. 改 Bundle ID（每人必须唯一）

- 选中 `XQAssist` target → Signing & Capabilities
- Team 选 `你的名字 (Personal Team)`
- Bundle Identifier 改成 `com.你的名字.xqassist`
- 选中 `XQBroadcast` target → 同样改 Team，Bundle ID 改成 `com.你的名字.xqassist.broadcast`

### 4. 免费账号必须删 App Group

免费个人团队没有 App Groups capability，不删会卡在 provisioning。两个 target 的 Signing & Capabilities 里各点一下 `App Groups` 的 `-` 按钮删掉。

删掉后扩展走「自己识别 + 自己算 + 本地通知」的降级路径，功能不受影响，只是主 App 里看不到 FEN 留档。

### 5. 打开开发者模式（iOS 16+）

```
设置 > 隐私与安全性 > 开发者模式 > 打开 > 重启手机
```

### 6. 跑起来

```text
1. 数据线连 iPhone，手机点「信任此电脑」
2. Xcode 顶部设备选你的 iPhone（第一次会转圈签名，约 1-3 分钟）
3. Cmd+R
4. 手机上若提示「不受信任的开发者」：
   设置 > 通用 > VPN与设备管理 > 开发者App > 点信任
5. 打开「象棋陪练」
```

### 7. 启动广播

```text
1. 打开目标象棋 App，进入对局
2. 从右上角下滑呼出控制中心
3. 长按「录屏」圆点
4. 列表里选「象棋陪练广播」→ 开始直播
5. 回到棋局，走棋后看通知横幅
6. 结束时控制中心点红色录制状态停止
```

控制中心里如果看不到扩展：进主 App 首页点「广播」区的系统按钮，它能强制拉起选择面板。

### 8. 7 天后掉签

免费账号签名有效期 7 天，到期 App 打不开。重新连 Mac，Xcode 里 Cmd+R 一次即可续期，不需要重装。

---

## 路线 B：没 Mac（GitHub Actions 编译 + Windows Sideloadly 签名）

### 1. 推代码

把 `xq-assist` 整个目录推到 GitHub 私有仓库，保证 `project.yml` 在仓库根。

### 2. 跑构建

仓库 `Actions` 页 → `build-ipa` → `Run workflow`，填一个自己的前缀（如 `com.zhangsan.xq`），等 5-8 分钟。

产物：`Actions > 这次运行 > Artifacts > XQAssist-unsigned`，里面是未签名 ipa。

### 3. Windows 端签名安装

```text
1. 装 iTunes（只为驱动，不必登录）+ Sideloadly
2. 手机连电脑，Sideloadly 识别到设备
3. Apple ID 栏填你的 Apple ID
4. 把 XQAssist-unsigned.ipa 拖进去
5. Advanced 里勾选「Enable extensions」相关项（不同版本叫法不同）
6. Start
```

Sideloadly 会分别给主 App 和 `.appex` 注册 App ID 并签名。免费账号一周内最多注册 10 个 App ID，本工程占 2 个。

### 4. 手机端

```text
设置 > 通用 > VPN与设备管理 > 信任
设置 > 隐私与安全性 > 开发者模式 > 打开 > 重启
```

### 5. 常见失败

| 报错 | 原因 | 处理 |
| :--- | :--- | :--- |
| `Provisioning profile doesn't support the App Groups` | 免费账号 + 保留 App Group | 两个 entitlements 清空，重跑 workflow |
| `Failed to sign app extension` | 扩展 ID 不在主 App 前缀下 | 确保扩展 ID = 主 ID + `.broadcast` |
| `Unable to install` | 设备未信任 / 未开开发者模式 | 按第 4 步走 |
| 装上但广播列表里没有 | 扩展未签进去 | 解压 ipa 检查 `Payload/XQAssist.app/PlugIns/XQBroadcast.appex` 是否存在 |

---

## 首次真机自检顺序

```text
1. 打开 App，首页「状态」显示运行 → 主流程起来了
2. 进「调试：手动 FEN 分析」，贴初始 FEN，点分析
   期望输出「炮二平五」附近着法 + 深度/节点/耗时
3. 点「跑 perft(1…3)」
   期望 44 / 1920 / 79666 全绿
4. 起广播，对着棋盘 App，看是否出通知
5. 不出通知 → 回头调 GlyphMatcher.threshold / 有子阈值
```

前 3 步不需要广播，能先把规则和搜索确认掉；第 4 步才是识别上线。

---

## 路线 C：全能签（Windows 端签名）

### 前置

- 未签名 ipa：GitHub Actions 的 `XQAssist-unsigned.ipa`，或 macOS 上 `scripts/build.sh` 出的 `build/ipa/`
- 全能签 + Apple 驱动（iTunes 或 Apple Devices）

### 先认清一个关键事实

未签名 ipa 里不带有效 entitlements，App Group 能不能用，取决于**全能签所选描述文件**，不是工程里的 `*.entitlements` 文件。

代码已经做了 nil 降级：`SharedStore.container == nil` 时不写共享文件，扩展直接本地算 + 发通知，不会崩。所以两种证书都能装，只是功能档位不同。

| 签名方式 | App Group | 扩展 | 有效期 | 输出形态 |
| :--- | :--- | :--- | :--- | :--- |
| Apple ID 免费签名 | 不支持 | 常签不进去 | 7 天 | 通知横幅 |
| 个人开发者证书 | 支持（描述文件含 group） | 支持 | 1 年 | 语音播报 + 界面留档 |
| 企业证书 | 看描述文件 | 支持 | 看证书 | 语音播报 + 界面留档 |

### 签名步骤

```text
1. 全能签导入 XQAssist-unsigned.ipa
2. 选签名方式：
   - 免费：填 Apple ID
   - 付费/企业：导入 p12 + mobileprovision
3. 勾选「签名扩展 / 包含 PlugIns / 一并签名 appex」这一类选项
4. 改包名的话，主包和扩展必须同前缀，例如
   com.zhangsan.xqassist 与 com.zhangsan.xqassist.broadcast
5. 开始签名 → 安装
6. 手机：设置 > 通用 > VPN与设备管理 > 信任
7. 手机：设置 > 隐私与安全性 > 开发者模式 > 打开 > 重启
```

主包里已经改成运行时扫 `PlugIns` 目录取真实扩展 ID，全能签改包名后不会出现「点了广播按钮却找不到扩展」的问题。

### 装完自检

```text
打开 App 看「状态」这一行：
  显示「监听中」        → App Group 生效，走语音播报路线
  显示「主站模式（无 App Group…）」 → 降级，靠通知横幅

点「调试 > 语音链路 > 测试播报」
  切到别的 App 或锁屏还能听到「炮二平五」 → 后台保活正常
```

### 失败对照

| 现象 | 原因 | 处理 |
| :--- | :--- | :--- |
| 控制中心广播列表没有本扩展 | appex 没签进去或 ID 不匹配 | 解压 ipa 确认 `Payload/XQAssist.app/PlugIns/XQBroadcast.appex` 存在，重签时勾选扩展 |
| 扩展一启动就退出 | 描述文件与扩展 entitlements 冲突 | 换不含 App Group 的描述文件重签 |
| 装上没有通知 | 通知权限没给 | 首次打开 App 时点允许 |
| 播报没声音 | 后台保活音频没起来 | 先点「测试播报」，仍在前台时确认有声音 |
| 识别一直不出结果 | 字体模板或透视角序不匹配 | 回 `README.md` 第五节调阈值 |

---

## 路线 D：企业证书（In-House，完整档位）

企业证书同时满足 App Group、App 扩展、免 UDID 分发三件事，本工程在这种情况下走完整链路：扩展写 FEN，主 App 语音播报。

### 1. 后台配置（Apple Developer Enterprise）

```text
1. Certificates：用现有 In-House 证书导出 p12；没有就新建
2. Identifiers > App IDs：
   - com.你的域名.xqassist            勾选 App Groups
   - com.你的域名.xqassist.broadcast  勾选 App Groups
3. Identifiers > App Groups：
   - 新建 group.com.你的域名.xqassist（全局唯一）
   - 回到两个 App ID，把该 group 勾选上
4. Profiles：
   - 主 App：新建 In House profile（Distribution > In House）
   - 扩展：新建 In House profile
   - 打开 profile 详情，确认 App Group 出现在 entitlements 里
```

### 2. 工程同步（四处字符串必须完全一致）

```text
App/Info.plist                      XQAppGroup
Broadcast/Info.plist                XQAppGroup
App/XQAssist.entitlements           com.apple.security.application-groups
Broadcast/XQBroadcast.entitlements  com.apple.security.application-groups
```

`SharedStore.groupID` 从 Info.plist 读取，Swift 代码不用改；改完这四处后重新出 ipa。

### 3. 全能签签名

```text
1. 导入 p12 和两个 mobileprovision
2. 主包匹配主 profile，扩展匹配扩展 profile
3. 勾选「签名扩展 / 包含 PlugIns」
4. 主包若要改名，扩展保持 ".broadcast" 后缀
5. 签名 → 安装
```

### 4. 设备信任

```text
设置 > 通用 > VPN与设备管理 > 企业级 App > 你的公司名 > 信任
设置 > 隐私与安全性 > 开发者模式 > 打开 > 重启（iOS 16+）
```

企业证书的信任条目叫「企业级 App」，不是「开发者 App」，两者别找错位置。

### 5. 完整档位的运行时行为

```text
扩展：5fps 取帧 → 识别 FEN → 连续两帧一致 → 写 App Group → Darwin 通知
主 App：静音音频保活 → 收到通知 → 读 FEN → 引擎 → 语音播报 + 界面留档
```

自检两步：打开 App 看「状态」是否显示「监听中」；点「调试 > 语音链路」测试播报，切后台仍能听到。

### 6. 企业证书专属失败对照

| 现象 | 原因 | 处理 |
| :--- | :--- | :--- |
| 安装卡在 Verifying / 打开闪退 | 企业证书未信任或被吊销 | 信任企业级 App；确认证书状态 |
| 状态显示「主站模式」 | entitlements 的 group 与 profile 不一致 | 四处字符串对齐后重签 |
| 扩展读不到共享文件 | 扩展 profile 没勾 App Group | 重新生成扩展 profile |
| 通知不弹 | 通知权限未给 | 首次启动允许通知 |
| 播报无声 | 后台保活未生效 | 先在前台点「测试播报」确认基础出声 |

### 7. 有效期

证书与 profile 一般 1 年。证书不变的情况下，只更新 profile 重签即可，设备无需重新信任。
