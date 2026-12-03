# 交接文档

这份文档让接手的人（或新的 AI 会话）不依赖之前的任何对话，就能接着做 Splitted。开始工作前先通读本文，再按需要读其他文档。

## 项目目标

做一个稳定可靠的 macOS 分区窗口管理器，类似 Windows 上 PowerToys 的 FancyZones，并在此基础上增加“按优先级自动归位”。起因是作者在用的 BentoBox 经常在新打开应用时第一次吸附失灵、第二次才正常，升级后更明显。

## 当前状态

- **已完成**：产品与技术文档，已推送到公开仓库 [YinanZhaoXometry/splitted](https://github.com/YinanZhaoXometry/splitted)。
- **M0 工程骨架已完成**（2026-12-03 验收：授权后重新编译三次，每次启动都检测到授权仍然有效）：
  - `Splitted.xcodeproj`：菜单栏应用（`LSUIElement`）、Hardened Runtime、不启用沙盒、Swift 6、最低 macOS 15。`Splitted/` 是 Xcode 的同步文件夹，往里加文件不需要改工程文件。
  - `Packages/SplittedCore`：布局数据模型和对应测试。
  - 菜单栏：暂停 / 恢复和自动归位开关只改内存状态；编辑布局、设置先置灰，分别在 M5、M6 实现。
  - 权限引导：每秒检测授权，授权后自动关闭引导窗口；撤销后图标变成警告并重新弹出引导。窗口里附有 `tccutil reset` 的恢复说明。
  - 签名：`Config/Signing.xcconfig` 默认用自签名证书“Splitted Development”（由 `scripts/create-signing-certificate.sh` 创建），本机可用 `Config/Signing.local.xcconfig` 改成 Apple Development 证书。
- **M1 核心逻辑已完成**（2026-12-03 验收：`swift test` 和 Xcode 的 ⌘U 都是 91 个测试全部通过，PRD 4.1 到 4.5 里每条和分区规则有关的验收标准都有对应测试）。`Packages/SplittedCore` 里新增：
  - `ZoneEngine`：坐标换算、命中检测、Option 跨区、占用计算、新窗口选区、启动时识别已吸附窗口、特殊窗口的落点、按中心点判断显示器。接口见[架构第 5 节](architecture.md#5-核心逻辑zoneengine)。
  - `LayoutEditing` 和 `LayoutTemplate`：编辑器的优先级规则、新建 / 移动 / 调整大小及 8 pt 对齐、四个模板。
  - `JSONFileStore`、`DocumentCodec`、`SettingsFile`：带版本迁移和 `.bak` 回退的 JSON 存储，以及设置文件。
  - `ScreenCoordinates`、`DisplayGeometry`、`DisplayKey`：全局坐标与 AppKit 坐标的换算和显示器的标识。
- **M2 窗口跟踪已实现**，测试矩阵还有一部分应用没跑冷启动测试（见下文“M2 验收”）：
  - `Splitted/Input/`：`WorkspaceMonitor`（应用启动、激活、退出、隐藏）、`AXObserverHub`（每个应用一个 `AXObserver`，回调转给连接）、`AppConnection`（每个应用一个 actor，执行器是它独占的串行队列；注册重试、窗口登记、通知处理、超时暂停）、`Reconciler`（每 2 秒对账）。
  - `Splitted/Windows/`：`WindowRegistry`（被跟踪窗口的唯一数据源）、AX 和系统窗口列表的封装、`_AXUIElementGetWindow` 的 `dlsym` 加载。
  - `Splitted/App/WindowTracker.swift` 把以上模块组装起来，有辅助功能授权时运行，授权撤销时停止。
  - `SplittedCore` 新增 `Tracking.swift`（标准窗口判定、窗口编号后备匹配、注册重试节奏、对账计划）和 `DiagnosticLog.swift`（日志行格式、轮转日志文件），都有单元测试。
  - 诊断日志写到 `~/Library/Logs/Splitted/splitted.log`（5 MB 轮转，保留 3 份），菜单“打开诊断日志”在 Finder 里定位它。
  - `scripts/cold-launch-test.sh`：冷启动测试，反复退出、启动应用，检查日志里每次都发现了首个标准窗口。
  - Debug 构建下用 `open --env SPLITTED_DROP_DISCOVERY_NOTIFICATIONS=1 <Splitted.app>` 启动，会屏蔽发现新窗口的通知，用来验收 PRD S3（只靠对账也能在 2 秒内发现新窗口）。
- **M3 自动归位已实现**（验收结果见下文“M3 验收”）：
  - `SplittedCore` 新增 `Placement.swift`：`AutoPlacement`（归位决定、启动时识别已吸附窗口、布局变化后核对）、`WindowFit`（应用限制尺寸时窗口应停的边框）、`SnapVerifier`（校验期状态机），都有单元测试。
  - `Splitted/Windows/WindowMover.swift`：设置位置并登记为吸附，校验期在后台进行。辅助功能调用是 `AppConnection` 的 `apply` 和 `readFrame`。
  - `Splitted/Placement/AutoPlacer.swift`：全局一个归位队列；非新窗口在登记时按 PRD 4.5 识别是否已吸附；`layouts.json` 被改过或显示器参数变化时重新核对吸附记录。
  - `Splitted/Support/LayoutStore.swift` 读 `layouts.json`，文件被改过就自动重读；`DisplayCatalog.swift` 列出显示器并换算坐标；`Splitted/Input/MouseActivity.swift` 是 M4 之前判断“用户有没有动这个窗口”的临时方案。
  - 布局怎么手写见 README 的“手写布局”。显示器标识在诊断日志的 `display.detected` 里。
  - `scripts/cold-launch-test.sh -p` 同时检查自动归位：每次都要等到 `snap.verified`，并且从发现窗口到设置完成不超过 1 秒。
- **下一步**：M4 拖动吸附。先写 `DragSession` 状态机的单元测试（可以放进 `SplittedCore`），再做 `EventTap` 和浮层。吸附直接复用 `WindowMover.snap`，`reason` 传 `drag`；`MouseActivity` 换成 `EventTap` 的事件。

M1 和原架构文档不同的两处，已经同步改进架构文档：

- 判断占用时，拿窗口实际边框和吸附时记录的 `targetFrame` 比，而不是和分区边框比，否则 Terminal 这类按字符网格调整大小的窗口永远不算占用。M3 的 `WindowMover` 要把 `ZoneEngine.fittedFrame` 的结果记为 `targetFrame`；保存布局或可用区域变化后要重新核对吸附状态。见[架构 4.3](architecture.md#43-占用不单独保存)。
- 设置的类型叫 `SettingsFile`，不叫 `Settings`，避免和 SwiftUI 的 `Settings` 场景重名。

M2 验收（2026-12-03）：

| 项目 | 结果 |
| --- | --- |
| 冷启动 50 次：Terminal、备忘录、计算器 | 三个应用各 50 次全部发现首个窗口；从启动命令到发现的中位数分别是 543、1740、706 毫秒。备忘录慢是因为它启动后约 1.7 秒才响应辅助功能请求 |
| 冷启动：VS Code | 只测了 2 次，都发现了；第 3 次 VS Code 没能正常退出，测试中止 |
| PRD S3：屏蔽发现新窗口的通知 | TextEdit 新开 5 个窗口，全部靠对账在 1.3 到 2.1 秒内发现 |
| 已运行应用新开窗口 | TextEdit、Terminal 各 3 次，全部靠焦点通知立即发现 |
| `swift test`、`xcodebuild test` | 119 个测试全部通过 |

还没测：测试矩阵里的 Finder、Safari、预览、Slack、Chrome、JetBrains、Xcode、Word / WPS、微信、飞书。这些要么是作者正在用的应用，要么会登录工作账号，需要作者自己挑时间跑 `scripts/cold-launch-test.sh -n 50 <bundle id>`。

M3 验收（2026-12-04，单台 3840 × 2160 显示器，“左大右二”布局）：

| 项目 | 结果 |
| --- | --- |
| PRD 4.4：依次打开三个窗口、第四个叠放、关掉右上后再开 | 通过。用 TextEdit 代替 Safari（作者正在用 Safari），三个窗口落在左、右上、右下；第四个叠放在左侧；退出 Terminal 后新窗口落进右上 |
| PRD 4.4：新启动的应用 1 秒内归位，冷启动 50 次无失败 | Terminal、备忘录、计算器各 50 次（`cold-launch-test.sh -p`），全部 `snap.verified`；从发现窗口到设置完成最慢 26 毫秒 |
| 同时出现多个新窗口 | 一次 AppleScript 连续新建 4 个 TextEdit 文档，测 3 轮，每轮都依次落在 1、2、3，第 4 个叠放到 1 |
| PRD 4.5：最小化、移出分区、重启 Splitted | 三项都通过。重启后三个吸附好的窗口都登记为占用，新窗口叠放到左侧 |
| 特殊窗口 | 计算器（不能调整大小）居中放进分区；Terminal 按字符网格取整，左上角对齐分区 |
| PRD S2：应用自己恢复位置 | VS Code 测了 1 次，没有覆盖吸附结果，所以重新设置的逻辑只有单元测试覆盖 |
| `swift test`、`xcodebuild test` | 149 个测试全部通过 |

还没验证、需要作者手动试的：

- 应用的设置窗口（⌘,）不被移动。命令行没有辅助功能权限，没法模拟按键。系统设置的主窗口会被归位，这符合 PRD 第 8 节“默认不排除”。
- 校验期里用户拖动窗口时停止校验（日志里是 `snap.userMoved`）。
- 测试矩阵里的其他应用跑 `scripts/cold-launch-test.sh -p -n 50 <bundle id>`，特别是会自己恢复窗口位置的微信、飞书。

已知限制：

- 按字符网格取整的窗口（例如 Terminal）比分区大或小几个点。Splitted 运行期间它们算作占用；但重启 Splitted 后，启动时的识别只允许 2 pt 误差，所以不会再被认作占用。
- Splitted 启动时已最小化的窗口不会被识别，恢复后也不会被补登记。这和 PRD“扫描当前屏幕上的标准窗口”一致。

M2 和原架构文档不同或补充的地方，已经同步改进架构文档：

- 新窗口的判定改为“跟踪开始时窗口列表里没有这个窗口编号”，不再比较窗口出现时间和应用启动时间。见[架构 6.1](architecture.md#61-新窗口自动归位) 第 2 点。
- 全屏不算在“标准窗口”的判定里，单独记录；`TrackedWindow.isManageable` 是两者的组合。
- 应用新开窗口时焦点通知先于窗口创建通知到达，两者都用来登记窗口。
- 注册重试期间的超时不计入“连续超时 3 次暂停 10 秒”。
- 日志行格式和轮转放在 `SplittedCore`，便于测试。

## 已经确定的决策

| 决策 | 结论 | 出处 |
| --- | --- | --- |
| 新窗口放哪里 | 先按优先级填空闲分区；全部占满后叠放到优先级 1 的分区 | [PRD 4.4](prd.md#44-新窗口按优先级自动归位) |
| 拖动时显示分区 | 默认显示，不需要按任何键 | [PRD 4.2](prd.md#42-拖动吸附) |
| 跨区方式 | 拖动时按住 Option，起点分区到当前分区的外接矩形 | [PRD 4.3](prd.md#43-option-跨区) |
| 第一优先级 | 稳定性，新应用首个窗口也要一次成功 | [PRD 4.6](prd.md#46-稳定性保障)、[架构第 7 节](architecture.md#7-稳定性设计) |
| 技术栈 | Swift 6、AppKit 加 SwiftUI、菜单栏应用、不启用沙盒、零第三方依赖 | [架构第 1 节](architecture.md#1-技术选型) |
| 纯逻辑与系统代码分离 | 分区计算放在本地 Swift Package `SplittedCore`，可单独测试 | [架构第 2 节](architecture.md#2-工程结构) |
| 私有 API | 只用 `_AXUIElementGetWindow`，通过 `dlsym` 加载并有后备方案 | [架构 8.1](architecture.md#81-私有-api-_axuielementgetwindow) |
| 不做的事 | 付费许可证、统计、联网、平铺式自动重排 | [PRD 第 3 节](prd.md#3-需求范围) |
| 开源 | MIT 许可证，仓库在 GitHub 账号 `YinanZhaoXometry` 下 | [LICENSE](../LICENSE) |

## 文档索引

| 文档 | 回答什么问题 |
| --- | --- |
| [product-overview.md](product-overview.md) | 为什么做、给谁用、和同类产品有什么不同 |
| [prd.md](prd.md) | 具体要做哪些功能、每个交互的规则、怎样算做完 |
| [architecture.md](architecture.md) | 怎么实现、模块怎么拆、怎么保证稳定、按什么顺序做 |
| [bentobox-analysis.md](bentobox-analysis.md) | 参考的竞品用了哪些系统能力、为什么会失灵 |

## 下一步：实现 1.0

严格按 [架构第 9 节](architecture.md#9-实现里程碑) 的里程碑顺序做，每个里程碑达到“完成标志”后再进入下一个。

| 顺序 | 里程碑 | 第一件事 | 怎么验收 |
| --- | --- | --- | --- |
| 1 | M0 工程骨架 | 建 Xcode 工程和 `Packages/SplittedCore`；在 Xcode 里给应用选一个固定的签名证书 | 授权辅助功能后重新编译三次，授权仍有效 |
| 2 | M1 核心逻辑 | 写 `ZoneEngine` 的单元测试，再实现 | `swift test` 通过，覆盖 PRD 里所有分区规则 |
| 3 | M2 窗口跟踪 | `AXObserverHub` 的注册重试和“注册后立即枚举” | 测试矩阵里每个应用冷启动 50 次，日志里首窗口全部被发现 |
| 4 | M3 自动归位 | 手写一份 `layouts.json`，实现 `WindowMover` 和 `AutoPlacer` | 通过 PRD 4.4、4.5 的验收标准 |
| 5 | M4 拖动吸附 | `EventTap` 和 `DragSession` 状态机，再做浮层 | 通过 PRD 4.2、4.3 的验收标准 |
| 6 | M5 布局编辑器 | 编辑规则先在 `LayoutEditing` 里写测试 | 通过 PRD 4.1 的验收标准 |
| 7 | M6 发布准备 | 设置、排除名单、开机自启、睡眠唤醒和显示器变化的自愈 | PRD 4.6、4.7 全部通过 |

开发时需要注意：

- 每次构建都要用同一个证书签名，否则辅助功能授权会失效，表现为“什么都不灵”。原因见 [架构 7.7](architecture.md#77-权限与签名s7)。
- 自签名证书没有 Team ID，开着 Hardened Runtime 时 App 无法加载自带的 dylib，启动即退出。所以 `Config/Signing.xcconfig` 关掉了 `ENABLE_DEBUG_DYLIB`，SwiftUI 预览因此不可用；以后也不要往 App 里嵌入动态库或框架。
- 第一次用自签名证书构建时，系统会询问 codesign 能否使用私钥，要选“始终允许”，否则每次构建都会卡在这个弹窗上。
- 辅助功能调用不要放在主线程上，见 [架构 7.6](architecture.md#76-隔离无响应的应用s6)。需要读写某个应用的窗口时，给它的 `AppConnection` 加命令，不要在别处直接调用。
- 判断监听是否可靠，看日志里的 `window.notificationMissed`：它表示新窗口是对账才发现的。`source=focus` 不算漏，见 [架构 6.1](architecture.md#61-新窗口自动归位) 第 4 点。
- 想看原始 AX 通知和窗口移动，用 `/usr/bin/log stream --level debug --predicate 'subsystem == "io.github.yinanzhaoxometry.splitted"'`（zsh 里 `log` 是内建命令，要写全路径）。
- 坐标换算只在一处做，见 [架构 6.3](architecture.md#63-设置窗口位置windowmover)。

## 仍是假设、需要确认的事项

| 事项 | 当前假设 |
| --- | --- |
| 产品名 | Splitted |
| Bundle ID | `io.github.yinanzhaoxometry.splitted` |
| 最低系统版本 | macOS 15 |
| 文档语言 | 简体中文 |
| 分区全满时叠放到优先级 1 是否总是合适 | 先这样做，用一段时间再评估 |
| 默认排除哪些应用 | 不默认排除，由用户添加 |
| 是否申请 Apple 开发者账号做 Developer ID 签名和公证 | 未定；没有账号时由用户自行编译 |

## 开发环境

作者当前环境，供参考：

- macOS 27.2，Apple Silicon
- Xcode 27.2
- Swift 6.4
- GitHub CLI（`gh`），仓库远端为 `origin`
