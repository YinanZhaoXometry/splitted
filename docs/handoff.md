# 交接文档

这份文档让接手的人（或新的 AI 会话）不依赖之前的任何对话，就能接着做 Splitted。开始工作前先通读本文，再按需要读其他文档。

## 项目目标

做一个稳定可靠的 macOS 分区窗口管理器，类似 Windows 上 PowerToys 的 FancyZones，并在此基础上增加“按优先级自动归位”。起因是作者在用的 BentoBox 经常在新打开应用时第一次吸附失灵、第二次才正常，升级后更明显。

## 当前状态

- **已完成**：产品与技术文档，已推送到公开仓库 [YinanZhaoXometry/splitted](https://github.com/YinanZhaoXometry/splitted)。
- **未开始**：App 代码。仓库里还没有 Xcode 工程。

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
- 辅助功能调用不要放在主线程上，见 [架构 7.6](architecture.md#76-隔离无响应的应用s6)。
- 坐标换算只在一处做，见 [架构 6.3](architecture.md#63-设置窗口位置windowmover)。

## 仍是假设、需要确认的事项

| 事项 | 当前假设 |
| --- | --- |
| 产品名 | Splitted |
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
