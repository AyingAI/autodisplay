# 用 Codex 适配自己的显示器

> **开源使用必读**：本项目不是插上任意显示器就能直接运行的通用成品。代码内置了硬件识别保护，未适配的显示器会被直接拒绝写入；当前默认值（三星 `LS27A600U` 的厂商/型号编号、`0–100` 值域、`1/2` 静音编码、写入音量自动取消静音等特性）**不能直接套用到其他型号**。请按下面流程先探测与试验，再修改源码编译使用。

## 1. 识别与只读探测

记录显示器型号、连接线、转接器/扩展坞、macOS 版本、HDR 状态、实体菜单中的 DDC/CI 开关。试验期间先退出其他自动调亮度/音量工具，避免相互覆盖。

```sh
# 1) 显示器型号识别（只输出 vendor/model 与分辨率，不含序列号或 UUID）
swift tools/display_info.swift

# 2) 默认音频输出识别（请先把 Mac 默认声音输出切到你的显示器；只输出前 8 位 UID 前缀）
swift tools/audio_info.swift

# 3) 只读探测亮度 (0x10)、音量 (0x62)、静音 (0x8D) 及显示器声明的能力列表
python3 tools/ddc_probe.py --feature 0x10 --feature 0x62 --feature 0x8d --capabilities
```

DDC 查询仍会向总线发送查询报文；“只读”指不发送 Set VCP、重置、输入切换或电源命令。工具会逐个查询外接 DDC 服务；应用的写入路径则要求恰好一个外接服务。

需要注意：
- 并非所有显示器都支持 `0x62`（音量）和 `0x8D`（静音）；部分显示器即使能读回 `0x62`，也可能只影响自带喇叭而不管 3.5mm 音频口。
- 如果亮度或音量不可读、回复校验失败或值域不合理（例如部分型号最大值不是 `100` 而是 `255` 或 `64`），先确认显示器 OSD 中已开启 **DDC/CI**，或排查线缆/扩展坞。

## 2. 可恢复的亮度与音量试验

### 2.1 亮度试验

先确认亮度原值和最大值，选择比当前值略高、自己可接受的试验值，不要直接沿用 `100`。亮度试验工具当前只接受 `0–100`；其他范围应先适配工具和原生代码。

```sh
python3 tools/ddc_brightness_trial.py \
  --brightness 40 --hold-seconds 5 \
  --report local/brightness-trial.json
```

### 2.2 音量与静音试验（如需键盘音量键 / 菜单音量控制）

播放一段有声视频或音乐（确认系统默认输出已选到显示器），运行可恢复音量试验，并**实际听声音是否变化**：

```sh
python3 tools/ddc_volume_trial.py \
  --volume 60 --hold-seconds 3 --test-mute \
  --report local/volume-trial.json
```

试验后打开 `local/volume-trial.json` 重点核对三件事：
1. `volume_restored` 与 `mute_restored` 是否均为 `true`，且 `differences_after_restore` 为 `{}`。
2. 静音编码是否为 `1` = 静音、`2` = 非静音（部分非标准固件可能相反或使用其他编码）。
3. `volume_write_auto_unmutes`：你的显示器在静音时写入 `0x62` 是否会自动解除静音（`LS27A600U` 为 `true`，部分显示器为 `false`）。

> 试验期间不要手动调整显示器菜单。`finally` 和信号处理会尽量执行恢复，但强制杀进程、拔线或断电仍可能中断恢复；请记录原始值，以便必要时通过实体菜单手动改回。报告放在被 Git 忽略的 `local/` 下。

## 3. 修改适配点

| 文件 | 核对与修改内容 |
| --- | --- |
| `NativeApp/Sources/DDC.swift` | 顶部的 `TargetDisplayProfile`（显示名、`vendorNumber`、`modelNumber`、`audioDeviceNameKeyword`、`audioDeviceUIDPrefix`、`brightnessMax`、`volumeMax`、`muteRawValue`、`unmuteRawValue`）、目标唯一性、外接服务绑定、`applyVolume` 写入顺序及等待时序 |
| `NativeApp/Sources/Volume.swift` | `AudioOutputMonitor.isTargetMonitorAudio(_:)` 的音频匹配逻辑（传输类型、名称/UID 前缀、不可系统调音判断）、音量步进与 `VolumeLogic` |
| `NativeApp/Sources/App.swift` | 固定观影亮度 `100`、初始日常亮度 `30`、`restorePending` 恢复标记、失败重试与退出恢复 |
| `NativeApp/Sources/Activity.swift` | 播放器 bundle ID（默认支持 IINA）、前台窗口与目标屏全屏判断 |
| `BrowserExtension/content.js` & `activity.mjs` | 网页视频元素、全屏容器、iframe、开放 Shadow DOM 与活跃标签判断 |
| `NativeApp/Resources/使用说明.html` | 适配后的型号名称与功能边界 |

**安全原则**：不要为了“兼容所有显示器”而删掉 `TargetDisplayProfile` 里的型号过滤与唯一外接屏校验。若需支持多块外接屏，必须先实现每块屏与其 `DCPAVServiceProxy` / `CoreAudio` 设备的精确一一绑定。

`BrowserExtension/manifest.json` 的 `key` 是公开公钥，用于固定扩展 ID。若 fork 时更换它，也要同步更新 `NativeApp/Resources/extension-id.txt`。每个浏览器实例的认证令牌在本机配对时单独生成。

## 4. 验收清单

按 README 构建和运行 `--self-test`、`tests/browser-activity.test.mjs` 后，再在实际硬件上逐项确认：

- **亮度自动化**：窗口播放保持日常亮度；目标屏全屏视频变亮；退出全屏 / 切换应用 / 暂停或关闭自动调整后正确恢复；睡眠唤醒与强制重启能回到日常亮度。
- **浏览器联动**：Chrome / Dia 各自配对成功；普通网页全屏（无视频）不会误调亮。
- **音量与键盘快捷键**：菜单滑块与静音按钮能真实改变声音；默认音频输出切到显示器时，`F10 / F11 / F12` 与 `Option + Shift + 音量键` 生效且快速连按不回跳；切回 Mac 扬声器或蓝牙耳机后，系统原生音量键立即恢复。

逻辑测试不能代替实际画面、实际听感、实体菜单和硬件读回。

## 可直接交给 Codex 的提示词

```text
请阅读本仓库的 README.md、docs/adapting-with-codex.md、NativeApp/Sources/DDC.swift、
NativeApp/Sources/Volume.swift、NativeApp/Sources/App.swift 和 NativeApp/Sources/PopoverUI.swift，
帮助我把 AutoDisplay 适配到我实际连接的显示器。

我的环境：
- Mac / macOS：待检测
- 显示器型号：待从设备信息中识别并由我确认
- 连接方式（直连、转接器、扩展坞）：待我补充
- 发声方式（显示器内置喇叭 / 3.5mm 音频口 / 不需要音量控制）：待我补充
- 日常亮度 / 观影亮度：先读取原值，再与我确认

请按以下顺序推进，不要跳过确认直接改代码：
1. 先只读运行 tools/display_info.swift、tools/audio_info.swift 和
   tools/ddc_probe.py --feature 0x10 --feature 0x62 --feature 0x8d --capabilities，
   解释厂商/型号编号、CoreAudio 识别信息以及亮度/音量/静音的支持情况和值域。
   不要猜测厂商私有码、不要直接开启自动化，也不要改变系统 HDR、输入、分辨率、刷新率、电源或恢复出厂设置。
2. 在我确认后，分别用 tools/ddc_brightness_trial.py 和（若支持音量）tools/ddc_volume_trial.py
   做一次保存原值、短暂写入、读回、自动恢复的试验，报告结果并让我听感/肉眼确认。
3. 试验通过后，通过 NativeApp/Sources/DDC.swift 中的 TargetDisplayProfile 集中适配我的型号与参数
   （保留唯一目标保护、多屏保护、失败恢复与退出恢复）；若我的显示器不需要或不支持音量控制，明确保留安全保护。
4. 运行 scripts/build.zsh、--self-test、tests/browser-activity.test.mjs 和 --probe-ddc，
   并引导我完成真机全屏、退出、睡眠唤醒及键盘音量键验收。
本机报告写入 local/，提交前排除设备标识、配对凭据和个人路径。
```
