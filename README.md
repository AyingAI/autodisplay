![AutoDisplay：全屏观影，自动调亮；退出全屏，恢复日常亮度](docs/cover.webp)

<img src="NativeApp/Resources/AppIcon.png" width="96" alt="AutoDisplay：太阳与播放键">

# AutoDisplay

**为外接显示器补齐 Mac 原本该有的亮度与音量体验。**

用 Mac 外接显示器时，有两个每天都会遇到、却很折腾人的小麻烦：

1. **看片太暗、办公太刺眼**：日常写代码或看文档习惯 30% 的柔和亮度，但一打开全屏电影，画面就显得发闷——总不能每次看片都伸手去按显示器背后的实体摇杆吧？
2. **音量键按了没反应**：通过 DisplayPort / HDMI / USB-C 连上显示器后，macOS 默认禁用外接音频设备的音量调节，按下键盘上的 `F10 / F11 / F12` 只会弹出一个冰冷的禁用图标，想调个声音还得一层层翻显示器菜单。

**AutoDisplay** 是一个常驻在菜单栏的小工具，用原生的 DDC/CI 硬件通信把这两件事一起解决了：全屏看视频时自动把显示器调亮到 100%，退出全屏立刻回到你原本的日常亮度；同时在菜单栏和键盘音量键上直接接管显示器的硬件音量与静音，用起来就像 Mac 自带屏幕一样顺手。

> [!IMPORTANT]
> **开源必读 · 非开箱即用通用软件**：显示器之间差异很大，程序内置了型号识别保护——**默认仅适配 Apple Silicon Mac + 三星 LS27A600U**（厂商 `19501`、型号 `29044`）。
> - 如果你用的是**其他型号显示器**：直接下载成品包会提示“未找到三星 LS27A600U”并拒绝写入硬件，**请先克隆源码并按 [用 Codex 适配自己的显示器](docs/adapting-with-codex.md) 完成探测、试验和代码适配后再编译使用**。
> - 如果你正好使用**同款三星 LS27A600U**：可以直接下载 Release 或源码编译体验。

---

## 核心体验

| 场景 | AutoDisplay 会做什么 |
| --- | --- |
| **全屏看视频（IINA / Chrome / Dia）** | 检测到目标屏幕上正在全屏播放视频，自动将显示器硬件亮度平滑调至 `100%` |
| **退出全屏 / 切走 / 暂停后切应用** | 立即恢复进入观影前读取到的日常亮度（默认 `30%`，以你实际设定为准） |
| **全屏暂停** | 保持观影亮度不变，继续看时不会闪来闪去 |
| **菜单栏控制面板** | 贴合 macOS 控制中心与 Liquid Glass 风格的紧凑面板：亮度 / 音量滑块、一键静音、偏离日常亮度时快捷“恢复 XX%”、双列磁贴开关 |
| **键盘音量键（F10 / F11 / F12）** | 当系统默认音频输出是 LS27A600U 时，自动接管键盘音量键（`±5%`、`Option + Shift + 音量键` 微调 `±1%`）并弹出悬浮横向音量 HUD；切回 Mac 扬声器或蓝牙耳机后自动交还系统控制 |
| **息屏 / 睡眠 / 断电重开 / 意外退出** | 亮屏或关闭显示器电源重开后，先恢复日常亮度并延迟复核确认，再重新检测全屏；退出应用自动恢复；即使被强行终止，下次启动也会根据恢复标记把亮度拉回日常值 |

程序只写入三项标准 DDC/CI 控制项：亮度（`0x10`）、扬声器音量（`0x62`）与静音（`0x8D`）。**不会改动系统 HDR 开关、显示器画面预设、分辨率、刷新率或颜色配置**。

---

## 安装与适配

### 情况一：你使用的是其他型号显示器（大多数开源用户）

不要直接运行 Release 压缩包，请按以下顺序为你的显示器完成一次适配（也可以直接把 [适配提示词](docs/adapting-with-codex.md#可直接交给-codex-的提示词) 交给 Codex / AI 编程助手协助完成）：

1. **克隆仓库并准备环境**（需要 Apple Silicon Mac 与 Xcode Command Line Tools；可选 Node.js / Python 3 用于探测与测试）：
   ```sh
   git clone https://github.com/AyingAI/autodisplay.git
   cd autodisplay
   ```
2. **只读识别你的显示器与音频设备**：
   ```sh
   swift tools/display_info.swift
   swift tools/audio_info.swift
   python3 tools/ddc_probe.py --feature 0x10 --feature 0x62 --feature 0x8d --capabilities
   ```
3. **做一次可自动恢复的写入试验**（确认画面亮度与实际声音确实受控，且能准确还原）：
   ```sh
   python3 tools/ddc_brightness_trial.py --brightness 40 --hold-seconds 5 --report local/brightness-trial.json
   python3 tools/ddc_volume_trial.py --volume 60 --hold-seconds 3 --test-mute --report local/volume-trial.json
   ```
4. **更新型号配置并本地构建**：打开 [DDC.swift](NativeApp/Sources/DDC.swift) 修改顶部的 `TargetDisplayProfile`（以及按需调整 `Volume.swift`），然后构建并验证：
   ```sh
   zsh scripts/build.zsh
   build/AutoDisplay.app/Contents/MacOS/AutoDisplay --self-test
   node tests/browser-activity.test.mjs
   build/AutoDisplay.app/Contents/MacOS/AutoDisplay --probe-ddc
   open build/AutoDisplay.app
   ```

> 详细步骤与排障见 [用 Codex 适配自己的显示器](docs/adapting-with-codex.md)。

### 情况二：你正好是同款三星 LS27A600U 用户

可以直接前往 [GitHub Releases](https://github.com/AyingAI/autodisplay/releases) 下载 `AutoDisplay-v0.2.2-macOS-arm64.zip` 解压后拖入「应用程序」打开（也可自行运行 `zsh scripts/build.zsh` 从源码构建）。

- **首次打开提示**：预编译包使用临时签名且未经过 Apple 公证；如系统拦截，右键应用选择「打开」，或在终端执行 `xattr -cr /Applications/AutoDisplay.app` 后再打开。
- **打开即启用自动化**：若未连接目标显示器或同时连接了多块外接 DDC 屏，应用会主动停止写入，避免误操作。

### 开启键盘音量键的小提示（辅助功能权限）

- 纯亮度自动化和菜单栏滑块**不需要任何系统权限**。
- 如果需要使用键盘上的 `F10 / F11 / F12` 控制显示器音量，点击面板提示中的「去开启 ›」会打开拖拽引导窗并跳转 **系统设置 → 隐私与安全性 → 辅助功能**，直接将引导窗里的应用图标拖入系统设置列表即可完成授权（无需翻找文件夹点「+」）。
- **如果你经常自己修改代码重新编译**：临时（ad-hoc）签名每次构建都会改变应用哈希，导致 macOS 要求移除旧项后重新授权。你可以在「钥匙串访问」创建一个名为 `AutoDisplay Local` 的本地代码签名证书（或通过环境变量传入 `AUTODISPLAY_SIGN_IDENTITY`），[build.zsh](scripts/build.zsh) 会自动识别并使用它签名，之后重新编译升级就不再掉权限了。

---

## 日常上手与浏览器连接

- **左键太阳图标**：打开控制面板，直接拖动亮度/音量滑块、点圆形图标静音，或通过底部的**自动增亮** / **键盘音量键**磁贴一键开关。
- **更多设置 ▾（或直接右键太阳图标）**：收拢了**恢复日常亮度**、**记住当前日常亮度**（用显示器物理菜单调过日常亮度后点一次即可更新基准值）、浏览器配对、权限入口与使用说明。
- **IINA**：开箱即用，无需插件。

### 连接 Chrome / Dia（各配对一次）

1. 左键太阳图标 → **更多设置 ▾** → **浏览器扩展文件夹…**（或直接右键太阳图标）。
2. 在浏览器打开扩展管理页（Chrome 为 `chrome://extensions`，Dia 为 `dia://extensions`），开启**开发者模式**，点击**加载已解压的扩展程序**，选中刚刚打开的 `BrowserExtension` 文件夹（不要选 `build` 或 `.app` 顶层目录）。
3. 回到太阳图标 → **更多设置 ▾** → **连接 Chrome** 或 **连接 Dia**，在打开的本机配对页点击**连接此浏览器**。
4. 刷新此前已打开的视频标签页，再进入视频全屏即可生效。

---

## 为什么自动调亮度，而不是切换 HDR 预设？

最初希望让程序在三星显示器的“个人设定 HDR”和“标准 HDR”之间自动切换。实测发现：在两个预设下通用模式码 `0xDC` 读回的值都是 `2`，即使能把数值写进 `0xDC`，也不代表真正切换了显示器菜单里的 HDR 模式；而硬件亮度 `0x10` 可以稳定完成 `30 → 100 → 30` 的写入、读回与恢复。

因此最终选择保留“个人设定 HDR”，专注做好自动调亮与硬件音量控制。完整调研记录见 [DDC 调查与结论](docs/ddc-investigation.md)。

---

## 适配范围与安全边界

| 项目 | 范围与保护机制 |
| --- | --- |
| **Mac 平台** | Apple Silicon；构建目标为 macOS 13 及以上（面板与音量 HUD 在 macOS 26/27 原生使用 `NSGlassEffectView` 液态玻璃，旧版系统回退 `NSVisualEffectView`） |
| **目标显示器** | 三星 LS27A600U（厂商 `19501`、型号 `29044`） |
| **多屏保护** | 仅当检测到唯一匹配目标屏且仅有 1 个可控外接 DDC 服务时才允许写入，防止调错屏幕 |
| **音量接管条件** | 仅当 macOS 默认音频输出为 LS27A600U（DisplayPort / HDMI 且系统原生不可调音量）时接管键盘音量键 |
| **网页视频识别** | 支持标准 `<video>`、部分同源/跨域 `iframe` 及开放 Shadow DOM；普通网页全屏（如全屏文档）不会误触发调亮 |
| **暂不支持** | Mac 内建屏幕、Intel Mac |

---

## 用 Codex 适配自己的显示器

仓库不仅包含针对 LS27A600U 的成品，也保留了一套完整的硬件调查与适配方法，方便你借助 Codex 适配自己的显示器：

1. **识别设备**：确认 Mac 架构、显示器型号、线缆连接与显示器 OSD 中的 DDC/CI 开关，读取厂商与型号编号。
2. **只读探测**：使用 `tools/ddc_probe.py` 确认 DDC 可通信、`0x10` / `0x62` / `0x8D` 当前值与最大值可读。
3. **可恢复写入试验**：用 `tools/ddc_brightness_trial.py` 与 `tools/ddc_volume_trial.py` 做一次可自动还原原值的短时写入验证。
4. **限定保护后接入**：在 `DDC.swift` 与 `Volume.swift` 中保留目标识别、范围校验和多屏保护。
5. **全流程验收**：逐项确认全屏、退出、切应用、键盘音量键、休眠唤醒与重启恢复。

[查看完整适配指南和可直接交给 Codex 的提示词 →](docs/adapting-with-codex.md)

---

## 隐私与仓库结构

- **绝不窥探隐私**：不截屏、不录屏，不向任何云端发送视频内容、网址、网页标题或按键内容。
- **最小化本地通信**：浏览器扩展仅向本机回环地址 `127.0.0.1:48741` 发送视频全屏状态布尔值，并校验扩展来源与随机配对令牌。
- **键盘拦截安全边界**：`MediaKeyTap` 仅在接管条件成立时监听 `F10 / F11 / F12`，放行其他所有按键与 `Command` / `Control` / `Option+音量键` 系统组合键。
- 公开整理原则见 [公开范围与整理记录](docs/open-source-scope.md)。

```text
NativeApp/Sources/       菜单栏应用、DDC 通信、全屏检测、音量控制、液态玻璃面板与自检
NativeApp/Resources/     应用图标、图标提示词、内置使用说明 HTML
BrowserExtension/        Manifest V3 网页视频状态检测扩展与本机配对页
tools/                   显示器/音频设备只读识别、DDC 探测、可恢复亮度/音量试验脚本
tests/                   浏览器视频活动选择逻辑单元测试
scripts/build.zsh        原生应用编译、图标打包与自动代码签名脚本
docs/                    设备适配指南、DDC 调查结论、开源范围说明
```

---

## 验证记录与致谢

- **自动化检查**：当前原生核心逻辑、HTTP 协议、亮度恢复机、音量状态机及界面布局自检共 `133` 项通过（模拟硬件），浏览器扩展状态判断 `10` 项通过。
- **真机实测**：已在 Apple Silicon Mac + 三星 LS27A600U 上完成亮度、音量（`0x62`）、静音（`0x8D`）、快速连按防跳变、IINA/Chrome/Dia 全屏联动、休眠唤醒与显示器断电重开恢复实测。
- **欢迎贡献兼容性记录**：如果你在其他显示器上验证成功，欢迎提交 Issue 或 PR 附上 Mac 架构、macOS 版本、显示器型号、线缆/扩展坞类型及读写恢复表现（请省略个人序列号、UUID 与本地日志）。

[MIT License](LICENSE)。应用图标与封面图由 OpenAI `image_gen` 生成，源图及提示词均随仓库提供。

底层 Apple Silicon `IOAVService` DDC 通信接口与帧格式参考了 [AppleSiliconDDC](https://github.com/waydabber/AppleSiliconDDC) 与 [m1ddc](https://github.com/waydabber/m1ddc)（仓库未打包其二进制或库文件，致谢见 [NOTICE](NOTICE)）。本项目与 Apple、Samsung、IINA 及相关浏览器无隶属关系。
