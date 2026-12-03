# Splitted

一款开源的 macOS 分区窗口管理器：在屏幕上画好分区并排好优先级，新打开的窗口会自己归位；拖动窗口时显示分区，松手即填满；按住 Option 可以让窗口横跨多个分区。

受 Windows PowerToys 的 FancyZones 和 macOS 上的 BentoBox 启发。本项目独立开发，与两者没有关联。

## 当前状态

**开发中。** 代码按 [技术架构](docs/architecture.md) 第 9 节的里程碑逐步实现。目前完成了 M0 工程骨架（菜单栏图标、辅助功能权限引导、固定证书签名）、M1 核心逻辑（`SplittedCore` 包里的分区计算、布局编辑规则、带版本迁移的存储格式，全部有单元测试）、M2 窗口跟踪（可靠地发现每个应用的窗口，包括刚启动的应用的第一个窗口，并写诊断日志）、M3 自动归位（新窗口按优先级放进空闲分区，并在之后 1.5 秒内确认没被应用改回去）和 M4 拖动吸附（拖动窗口时显示分区，松手吸附；按住 Option 跨区；Esc 取消）。

还没有布局编辑器，布局要先手写，见下文“手写布局”。

## 计划中的功能（1.0）

- **自由画分区**：在屏幕上直接拖出矩形分区，边缘自动对齐，也可以从模板开始。
- **分区优先级**：每个分区有一个优先级数字，1 最高。
- **新窗口自动归位**：新窗口先进优先级最高的空闲分区；全部占满后叠放到优先级 1 的分区。
- **拖动吸附**：拖动窗口时显示所有分区，光标所在分区高亮，松手后窗口填满分区。
- **Option 跨区**：拖动时按住 Option，窗口可以同时占据多个分区。
- **稳定优先**：新启动的应用的第一个窗口也要一次吸附成功；升级、睡眠唤醒、插拔显示器后自动恢复。

完整需求见 [PRD](docs/prd.md)。

## 文档

| 文档 | 内容 |
| --- | --- |
| [产品描述](docs/product-overview.md) | 定位、目标用户、核心价值、与同类产品的差异 |
| [PRD](docs/prd.md) | 功能需求、交互规则、验收标准、测试矩阵 |
| [技术架构](docs/architecture.md) | 技术选型、模块划分、数据模型、稳定性设计、里程碑 |
| [BentoBox 拆解](docs/bentobox-analysis.md) | 竞品的技术栈、功能和失灵原因分析 |
| [交接文档](docs/handoff.md) | 已定决策、当前进度、下一步要做什么 |

## 系统要求（计划）

- macOS 15 或更高版本
- Apple Silicon 或 Intel
- 需要授予“辅助功能”权限，用于移动和调整其他应用的窗口

Splitted 不联网，不收集任何数据。

## 从源码构建

需要 Xcode 27 或更高版本。

### 1. 准备一个固定的签名证书

macOS 按代码签名记录辅助功能授权。每次构建都必须用同一个证书签名，否则每次重新编译后授权都会失效，表现为“什么都不灵”。二选一：

- **自签名证书（不需要 Apple ID）**：运行一次 `scripts/create-signing-certificate.sh`，它会在登录钥匙串里创建名为“Splitted Development”的证书。`Config/Signing.xcconfig` 默认就用这个证书。
- **Apple Development 证书**：在 Xcode 的设置里登录 Apple ID，然后新建 `Config/Signing.local.xcconfig`（已被 git 忽略）：

  ```
  CODE_SIGN_STYLE = Automatic
  CODE_SIGN_IDENTITY = Apple Development
  DEVELOPMENT_TEAM = <你的 Team ID>
  ```

### 2. 构建和测试

打开 `Splitted.xcodeproj`，选 `Splitted` scheme 运行（⌘R）或测试（⌘U）。也可以用命令行：

```bash
xcodebuild -scheme Splitted -derivedDataPath build/DerivedData build
xcodebuild -scheme Splitted -derivedDataPath build/DerivedData test

# 只测纯逻辑
cd Packages/SplittedCore && swift test
```

首次运行时按引导在“系统设置 → 隐私与安全性 → 辅助功能”里打开 Splitted。如果换过签名证书，列表里的旧记录会失效，先执行 `tccutil reset Accessibility io.github.yinanzhaoxometry.splitted` 再重新授权。

### 3. 手写布局

布局编辑器做好之前，布局写在 `~/Library/Application Support/Splitted/layouts.json` 里。Splitted 发现文件被改过会自动重新读，不需要重启。

1. 启动 Splitted，在诊断日志（菜单“打开诊断日志”）里找 `display.detected` 这一行，`key=` 后面是这台显示器的标识。
2. 按下面的格式写文件。`rect` 是相对可用区域（去掉菜单栏和 Dock）的比例，原点在左上角；`priority` 从 1 开始连续编号，1 最高；每个 `id` 都要是不重复的 UUID（可以用 `uuidgen` 生成）。

```json
{
  "schemaVersion": 1,
  "displays": [
    {
      "displayKey": "<display.detected 里的 key>",
      "layout": {
        "id": "<UUID>",
        "name": "左大右二",
        "zones": [
          { "id": "<UUID>", "priority": 1, "rect": { "x": 0, "y": 0, "width": 0.6667, "height": 1 } },
          { "id": "<UUID>", "priority": 2, "rect": { "x": 0.6667, "y": 0, "width": 0.3333, "height": 0.5 } },
          { "id": "<UUID>", "priority": 3, "rect": { "x": 0.6667, "y": 0.5, "width": 0.3333, "height": 0.5 } }
        ]
      }
    }
  ]
}
```

读取结果记在日志的 `layouts.loaded` 里；格式不对时 `problems=` 会写明原因。

### 4. 稳定性测试脚本

- `scripts/cold-launch-test.sh`：反复冷启动应用，检查每次都发现了它的第一个窗口；加 `-p` 同时检查自动归位。
- `scripts/drag-test.sh`：让 Debug 构建的 Splitted 用合成的鼠标事件拖动窗口，检查吸附、跨区、Esc 和改大小。测试期间会移动鼠标指针。

`cold-launch-test.sh` 和 `drag-test.sh -c` 会反复启动和退出所列应用，不要列正在使用的应用。用法见脚本开头的注释。

## 许可证

[MIT](LICENSE)
