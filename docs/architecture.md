# Splitted 技术架构

本文说明 Splitted 1.0 怎么实现 [PRD](prd.md) 里的 P0 需求。重点是两件事：模块怎么拆，以及怎么做到“新应用的第一个窗口也一次成功”。

## 1. 技术选型

| 项目 | 选择 | 理由 |
| --- | --- | --- |
| 语言 | Swift 6，开启严格并发检查 | 原生、类型安全；并发检查能在编译期挡住跨线程访问窗口状态的错误 |
| 界面 | AppKit 做分区浮层、布局编辑器和菜单栏；SwiftUI 做设置和权限引导窗口 | 浮层要求低延迟和精确的窗口层级控制，AppKit 更可控；设置页用 SwiftUI 写得快 |
| 运行形态 | 菜单栏应用，`LSUIElement = true` | 没有 Dock 图标，常驻后台 |
| 最低系统 | macOS 15 | 和 BentoBox 一致，可用较新的 `SMAppService`、Swift Testing 等 |
| 沙盒 | 不启用 | 沙盒应用不能通过辅助功能接口控制其他应用的窗口 |
| Hardened Runtime | 启用 | 公证需要；不影响辅助功能接口 |
| 第三方依赖 | 无 | 减少升级时的不确定性；需要的能力系统都有 |
| 测试 | Swift Testing | 纯逻辑模块全覆盖单元测试 |

### 用到的系统接口

| 能力 | 接口 |
| --- | --- |
| 读写窗口位置和大小 | `AXUIElement`（辅助功能接口） |
| 监听窗口创建、销毁、最小化、移动 | `AXObserver` |
| 应用启动和退出 | `NSWorkspace` 通知 |
| 全局鼠标和按键 | `CGEventTap` |
| 屏幕上的窗口列表、层级、窗口编号 | `CGWindowListCopyWindowInfo` |
| AX 窗口与窗口编号的对应 | `_AXUIElementGetWindow`（私有，见 8.1） |
| 显示器身份与变化 | `CGDisplayCreateUUIDFromDisplayID`、`NSApplication.didChangeScreenParametersNotification` |
| 开机自启 | `SMAppService.mainApp` |
| 日志 | `os.Logger` 加本地日志文件 |

## 2. 工程结构

```
splitted/
├── Splitted.xcodeproj
├── Splitted/                       应用本体，依赖系统接口
│   ├── App/                        启动、菜单栏、各模块的组装
│   ├── Input/                      EventTap、WorkspaceMonitor、AXObserverHub、AppConnection、Reconciler
│   ├── Windows/                    WindowRegistry、WindowMover、AX 调用封装
│   ├── Placement/                  DragSession、AutoPlacer
│   ├── UI/                         ZoneOverlay、LayoutEditor、设置、权限引导
│   └── Support/                    Diagnostics、Permissions、DisplayCatalog、LayoutStore
├── Packages/SplittedCore/          纯逻辑，不依赖 AppKit 和系统窗口接口
│   ├── Sources/SplittedCore/       几何、分区、布局、ZoneEngine、编辑规则、存储格式
│   └── Tests/SplittedCoreTests/
└── docs/
```

`SplittedCore` 是一个本地 Swift Package，可以脱离应用单独用 `swift test` 跑测试。所有“窗口应该去哪里”的判断都放在这里，应用本体只负责采集事件和执行移动。

## 3. 模块与数据流

```mermaid
flowchart TD
  subgraph inputLayer [输入层]
    MouseTap[EventTap]
    AXHub[AXObserverHub]
    AppMonitor[WorkspaceMonitor]
    Reconciler[Reconciler]
  end
  subgraph coreLayer [核心层]
    Registry[WindowRegistry]
    DragSession[DragSession]
    ZoneEngine[ZoneEngine]
    AutoPlacer[AutoPlacer]
    LayoutStore[LayoutStore]
  end
  subgraph outputLayer [输出层]
    WindowMover[WindowMover]
    ZoneOverlay[ZoneOverlay]
    LayoutEditor[LayoutEditor]
  end
  AppMonitor --> AXHub
  AXHub --> Registry
  Reconciler --> Registry
  MouseTap --> DragSession
  Registry --> DragSession
  Registry --> AutoPlacer
  DragSession --> ZoneEngine
  AutoPlacer --> ZoneEngine
  LayoutStore --> ZoneEngine
  LayoutEditor --> LayoutStore
  DragSession --> ZoneOverlay
  DragSession --> WindowMover
  AutoPlacer --> WindowMover
  WindowMover --> Registry
```

### 各模块职责

| 模块 | 所在层 | 职责 |
| --- | --- | --- |
| `WorkspaceMonitor` | 输入 | 监听应用启动、退出、隐藏、显示；启动时枚举已运行的应用。只关心普通应用（`activationPolicy == .regular`）。 |
| `AXObserverHub` | 输入 | 给每个应用注册 `AXObserver`，接收窗口创建、销毁、最小化、恢复、移动、改大小、进入全屏等通知。注册失败时退避重试。 |
| `Reconciler` | 输入 | 每 2 秒用系统窗口列表对账，补上漏掉的窗口、清理已经消失的窗口。 |
| `EventTap` | 输入 | 在独立线程上运行的全局事件监听，采集鼠标按下、拖动、松开、修饰键变化和 Esc。 |
| `WindowRegistry` | 核心 | 当前所有被跟踪窗口的唯一数据源：窗口编号、所属应用、AX 元素、是否标准窗口、吸附状态。 |
| `DragSession` | 核心 | 一次拖动的状态机，决定何时显示浮层、高亮哪个分区、松手后吸附到哪里。 |
| `AutoPlacer` | 核心 | 新窗口出现时决定是否归位、归位到哪里。 |
| `ZoneEngine` | 核心（`SplittedCore`） | 纯函数：命中检测、跨区计算、按优先级选区、占用计算、坐标换算。 |
| `LayoutStore` | 核心 | 读写布局和设置文件，按显示器查找布局。 |
| `WindowMover` | 输出 | 把窗口设成目标位置和大小，并在之后的校验期里确认结果。 |
| `ZoneOverlay` | 输出 | 每块屏幕一个透明浮层面板，画分区、高亮和跨区轮廓。 |
| `LayoutEditor` | 输出 | 布局编辑器界面，编辑规则调用 `SplittedCore` 里的 `LayoutEditing`。 |
| `Diagnostics` | 支撑 | 统一的日志入口，同时写系统日志和本地文件。 |

## 4. 数据模型

### 4.1 持久化数据（`SplittedCore`）

```swift
/// 相对显示器可用区域的比例坐标，原点在左上角，取值 0...1。
struct NormalizedRect: Codable, Hashable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

struct Zone: Codable, Identifiable, Hashable {
    let id: UUID
    var rect: NormalizedRect
    /// 1 为最高，同一布局内从 1 开始连续且不重复。
    var priority: Int
}

struct Layout: Codable, Identifiable {
    let id: UUID
    var name: String
    var zones: [Zone]
}

/// 1.0 每台显示器一个布局；P1 支持多个布局时改为 layouts 数组加 activeLayoutID。
struct DisplayLayout: Codable {
    /// 显示器 UUID 可用时用 UUID，否则用 "size:宽x高" 作为后备键。
    var displayKey: String
    var layout: Layout
}

struct LayoutsFile: Codable {
    var schemaVersion: Int          // 1.0 为 1
    var displays: [DisplayLayout]
}

/// 不叫 Settings，避免和 SwiftUI 的 Settings 场景重名。
struct SettingsFile: Codable {
    var schemaVersion: Int
    var paused: Bool
    var autoPlaceEnabled: Bool
    var launchAtLogin: Bool
    var excludedBundleIDs: [String]
    var overlayOpacity: Double
    var highlightColorHex: String?  // nil 表示跟随系统强调色
    var verboseLogging: Bool
}
```

存储位置：

- `~/Library/Application Support/Splitted/layouts.json`
- `~/Library/Application Support/Splitted/settings.json`
- `~/Library/Logs/Splitted/splitted.log`（按 5 MB 轮转，保留 3 份）

写入时先写临时文件再原子替换，并保留上一版为 `.bak`（当前文件已损坏时不覆盖 `.bak`）。读取时按 `schemaVersion` 依次迁移到当前版本；解析失败就用 `.bak`，再失败就从空布局开始，并在日志里记一条。比当前版本还新的文件同样算解析失败。`settings.json` 里缺少的字段用默认值，同一版本内新增设置项不需要迁移。这些规则由 `SplittedCore` 里的 `JSONFileStore` 和 `DocumentCodec` 实现，应用里的 `LayoutStore` 只负责决定文件位置和写日志。

用比例坐标保存，是为了在分辨率、缩放比例或 Dock 位置变化后自动适配，不需要重画。

### 4.2 运行时数据（应用本体）

```swift
struct TrackedWindow {
    let windowID: CGWindowID
    let pid: pid_t
    let bundleID: String?
    let element: AXElement          // AXUIElement 的 Sendable 包装
    var subrole: String?
    var isStandard: Bool
    var frame: CGRect?
    var isMinimized: Bool
    var isFullScreen: Bool
    let isNew: Bool                 // 见 6.1 第 2 点
    let firstSeen: ContinuousClock.Instant
    var snap: SnapState
}

enum SnapState {
    case unsnapped
    /// 坐标都是全局坐标（左上角原点）。zoneIDs 可以有多个（跨区）；zoneFrame 是这些分区吸附时的外接矩形，
    /// 用来在布局或可用区域变化后核对；targetFrame 是应用接受后窗口应停的边框，见 4.3。
    case snapped(displayKey: String, zoneIDs: Set<Zone.ID>, zoneFrame: CGRect, targetFrame: CGRect)
}
```

`WindowRegistry` 以 `windowID` 为键保存 `TrackedWindow`，另记被隐藏的应用，只在主线程（`@MainActor`）上读写。

### 4.3 占用不单独保存

“哪些分区被占用”不存成状态，而是每次需要时由 `ZoneEngine` 现算：输入当前布局和所有 `snapped` 且可见的窗口的实际位置，输出被占用的分区集合。这样就不会出现“窗口早关了但分区还标着占用”这种状态不同步的问题。

判断时拿窗口的实际边框和吸附时记录的 `targetFrame` 比，而不是和分区边框比。应用限制了窗口尺寸时（字符网格、最小尺寸、不能调整大小），`WindowMover` 把 `ZoneEngine.fittedFrame` 的结果记为 `targetFrame`，这类窗口才能被算作占用。代价是布局或可用区域变化后 `targetFrame` 会过时，所以 `layouts.json` 被改过、或者收到 `didChangeScreenParametersNotification`（Dock、分辨率、显示器变化）后，`AutoPlacer.revalidate` 逐个核对吸附窗口：它的分区都还在、外接矩形仍等于 `zoneFrame` 的保留，否则标为 `unsnapped`；然后把正好停在新分区里的窗口登记为吸附。

“可见”的判断和实际边框分开取：是否在当前桌面上看系统窗口列表的 `isOnScreen`；实际边框用登记表里的 `frame`。刚设置完位置的几毫秒里，窗口列表和移动通知都还是旧边框，`WindowMover` 每次回读后直接把结果写进登记表，紧接着分配的下一个窗口才能看到它已占用分区（实测连续新建 4 个窗口时，不这样做会全部落进同一个分区）。

## 5. 核心逻辑：`ZoneEngine`

`ZoneEngine` 是 `SplittedCore` 里的一组纯函数，不碰任何系统接口，可以完整单元测试。

```swift
enum ZoneEngine {
    /// 比例坐标换算成全局坐标（左上角原点）。四条边各自取整，相邻分区的公共边换算后仍然重合。
    static func frame(of rect: NormalizedRect, in visibleFrame: CGRect) -> CGRect

    /// 光标命中的分区：面积最小者优先，面积相同取优先级高的。边界算命中。
    static func hitTest(_ point: CGPoint, zones: [Zone], visibleFrame: CGRect) -> Zone?

    /// Option 跨区：起点和终点分区的外接矩形，以及与它有面积重叠的所有分区（只共用一条边不算）。
    static func span(from anchor: Zone, to current: Zone, zones: [Zone],
                     visibleFrame: CGRect) -> ZoneSpan

    /// 当前被占用的分区，见 4.3。tolerance 默认 2 pt。
    static func occupiedZones(zones: [Zone], snappedWindows: [SnappedWindow],
                              tolerance: CGFloat) -> Set<Zone.ID>

    /// 新窗口的目标分区：优先级最高的空闲分区；全满则取优先级 1。
    static func zoneForNewWindow(zones: [Zone], occupied: Set<Zone.ID>) -> Zone?

    /// Splitted 启动时识别已吸附的窗口：边框与某个分区或某次跨区的目标区域误差在 2 pt 内。
    static func snapMatching(_ windowFrame: CGRect, zones: [Zone], visibleFrame: CGRect,
                             tolerance: CGFloat) -> ZoneSpan?

    /// 应用没接受目标大小时窗口应停的位置（PRD 4.2 特殊窗口）。
    static func fittedFrame(windowSize: CGSize, isResizable: Bool, target: CGRect,
                            visibleFrame: CGRect) -> CGRect

    /// 窗口所在的显示器，以中心点判断。
    static func display(for windowFrame: CGRect, among displays: [DisplayGeometry]) -> DisplayGeometry?
}
```

全局坐标和 AppKit 坐标的换算是同一包里的 `ScreenCoordinates.flip`，应用里只有 `DisplayCatalog` 调用它。

自动归位用到的组合判断也在这个包的 `Placement.swift` 里：`AutoPlacement.decide`（新窗口要不要归位、去哪个分区、为什么不处理）、`AutoPlacement.adoption`（启动时识别已吸附的窗口）、`AutoPlacement.isSnapStillValid`（布局变化后核对吸附记录）、`WindowFit`（见 6.3）和 `SnapVerifier`（见 7.2）。PRD 4.4、4.5 的验收场景在 `PlacementTests` 里按顺序模拟了一遍。

布局编辑器的规则（新建、删除后重新编号、交换优先级、设为最高或最低、边缘对齐、最小尺寸、16 个上限、修复读进来的布局）和四个模板放在同一个包的 `LayoutEditing`、`LayoutTemplate` 里，同样是纯函数。几何部分用编辑坐标：以可用区域左上角为原点、单位 pt，保存时再换成比例坐标。右键“设为最高优先级”是把它挪到第 1、其余顺延，和点击数字时的“互换”不同。

## 6. 关键流程

### 6.1 新窗口自动归位

```mermaid
sequenceDiagram
  participant App as TargetApp
  participant Hub as AXObserverHub
  participant Reg as WindowRegistry
  participant Placer as AutoPlacer
  participant Engine as ZoneEngine
  participant Mover as WindowMover
  App->>Hub: kAXWindowCreatedNotification
  Hub->>Reg: register window
  Reg->>Placer: newWindow event
  Placer->>Placer: check standard, not excluded, not dragging
  Placer->>Engine: occupiedZones then zoneForNewWindow
  Engine-->>Placer: target zone
  Placer->>Mover: move to target frame
  Mover->>App: set position, size, position
  Mover->>App: read back at 50, 150, 400, 800, 1500 ms
  Mover->>Reg: mark snapped
```

要点：

1. **先注册监听，再枚举窗口**。给应用注册 `AXObserver` 成功后，立即读一遍它的 `kAXWindowsAttribute`。这样即使窗口在注册完成前就已经创建，也不会漏掉。实测应用启动通知通常晚于首个窗口出现，所以冷启动时首个窗口大多是靠这次枚举发现的。
2. **判断新窗口**：跟踪开始时记下系统窗口列表里所有窗口的编号（包括其他桌面上和最小化的窗口），之后登记的窗口不在这份名单里，就是新窗口。窗口编号由窗口服务器分配、不会重复，这样不必比较窗口出现时间和应用启动时间，从其他桌面切回来时露出的旧窗口也不会被误当成新窗口。
3. **判断标准窗口**：`AXRole` 为 `AXWindow`、`AXSubrole` 为 `AXStandardWindow`、不是模态窗口、有关闭、最小化、缩放按钮中的至少一个、窗口层级为 0。按钮这一条是 M3 实测加的：TextEdit 启动时的“打开”面板（`AXIdentifier` 为 `open-panel`）子角色也是标准窗口，但三个按钮都没有。全屏是窗口会进出的状态，单独记录；拖动吸附和自动归位只处理“标准且不在全屏”的窗口。子角色在窗口刚创建时可能还是 `AXUnknown`，不是标准窗口的会在 100、300、1000 毫秒后各再判断一次。
4. **发现新窗口的通知**：应用新开窗口时，焦点窗口变化和主窗口变化通知通常先于窗口创建通知到达，三者都用来登记窗口，以先到的为准。
5. **全局只有一个归位队列**。同一时刻出现多个新窗口时（例如应用恢复了 3 个窗口），按出现顺序逐个分配，每分配一个就重新计算占用，避免几个窗口抢到同一个分区。

### 6.2 拖动吸附与 Option 跨区

`DragSession` 的状态机：

```mermaid
stateDiagram-v2
  [*] --> Idle
  Idle --> Pressed: mouseDown on standard window
  Pressed --> Idle: mouseUp
  Pressed --> Idle: window size changed
  Pressed --> Moving: window origin changed
  Moving --> Spanning: Option down
  Spanning --> Moving: Option up
  Moving --> Idle: Esc
  Spanning --> Idle: Esc
  Moving --> Idle: mouseUp then snap to hit zone
  Spanning --> Idle: mouseUp then snap to span frame
```

要点：

1. **按下鼠标时不向应用发辅助功能请求**。用系统窗口列表找出光标下最上层、层级为 0 的窗口编号，再到 `WindowRegistry` 里取早已准备好的 AX 元素。窗口列表由窗口服务器直接返回，不经过目标应用，所以新启动的应用还没就绪时也不会失败。这是针对“第一次拖动失灵”的关键设计。层级不为 0 的窗口（菜单、浮动面板、程序坞）直接跳过：按在它们上面时选中的是下面的普通窗口，它不会动，所以不会误触发。按下的窗口还没登记（应用刚启动、注册还在重试）也照样跟踪，松手时让它的连接补枚举一次，最多等 1 秒。
2. **判断是在移动还是改大小**：拖动事件到达时从窗口列表读一次该窗口的边框，最多每 16 毫秒一次，松手时再强制读一次。原点变了而尺寸没变，就进入 `Moving`；尺寸变了就退出。不用单独的定时器：窗口只会跟着鼠标动，鼠标不动时没有必要读。
3. **Option 状态直接从鼠标事件的修饰键标志里读**，同时也监听修饰键变化事件，这样光标不动时按下或松开 Option 也能立即生效。安全输入时收不到修饰键变化事件，仍可以从拖动事件里读到。
4. **Esc 是唯一会被拦截的按键**，而且只在 `Moving` 或 `Spanning` 状态下拦截，其余事件一律原样放行。拦截了按下，同一次按键的自动重复和松开也一起拦截。
5. **松手后等窗口服务器完成移动**（下一个运行循环）再设置目标位置，否则会被系统的拖动收尾覆盖。
6. **跨区的几个边界情况**：开始移动时已经按着 Option，直接进入 `Spanning`，起点是这时光标所在的分区。跨区中光标离开所有分区，不高亮，起点保留，松手不吸附。光标移到另一台显示器上，起点改为在那台显示器上第一个进入的分区。

纯逻辑在 `SplittedCore` 的 `Drag.swift` 里：`DragSession`（状态机）和 `DragTargeting.windowUnder`（按下时光标下的窗口），有单元测试。应用里的 `EventTap` 采集事件，`DragCoordinator` 把事件和边框采样交给状态机，按结果控制 `ZoneOverlay`、Esc 拦截和 `WindowMover`。

### 6.3 设置窗口位置：`WindowMover`

1. 把目标区域从比例坐标换算成全局坐标。辅助功能接口和窗口列表用左上角原点、以主显示器为基准的坐标，`NSScreen` 用左下角原点，两者的换算只在 `ZoneEngine.frame` 和 `DisplayCatalog` 里做，其他地方不碰。
2. 如果应用开启了 `AXEnhancedUserInterface`（常见于开过旁白或某些辅助工具的情况），暂时关掉，设完再恢复。它会让某些应用以动画方式改大小，导致结果不准。
3. 按“位置、大小、位置”的顺序设置。先移位置，避免窗口放大时撞到屏幕边缘被系统挡住；最后再设一次位置，修正应用在改大小时自己挪动的偏差。
4. 不能调整大小的窗口（`kAXSizeAttribute` 不可写）只设位置，居中放进目标区域。
5. 回读实际边框，用 `WindowFit.expectedFrame` 按应用接受的尺寸算出窗口应停的边框：尺寸误差在 2 pt 内就是目标区域，否则是 `ZoneEngine.fittedFrame` 的结果。位置不对就再设一次位置。这个边框记为 `targetFrame`。
6. 设置时返回错误的步骤只记进日志，不算失败：有的应用报错但其实设置成功了，以回读结果为准。窗口已失效（`invalidUIElement`）或回读失败才算失败。
7. 进入校验期，见 7.2。

以上辅助功能调用都在窗口所属应用的 `AppConnection` 上执行（`apply`、`readFrame` 两个方法），`WindowMover` 本身在主线程上，只负责安排和记账。

## 7. 稳定性设计

这一节对应 PRD 4.6 的 S1 到 S8。

### 7.1 监听注册的重试（S1）

应用刚启动时，给它注册 `AXObserver` 或读取窗口列表常会失败，错误码通常是 `kAXErrorCannotComplete` 或 `kAXErrorNotImplemented`。处理方式：

- 收到应用启动或激活通知后立即尝试注册（激活通知常常先到）；失败就按 50、100、200、400、800 毫秒，之后每 1 秒的节奏重试，最长持续 30 秒。
- 一次尝试包括：注册窗口创建通知（必须成功）、注册焦点窗口和主窗口变化通知（失败不影响结果，之后在 30 秒内每秒补一次）、读取窗口列表。
- 30 秒后仍失败，记一条日志，交给 `Reconciler` 继续兜底：对账发现这个应用有没登记的窗口时，直接枚举它的窗口，并且每 10 秒最多再试一次注册。
- 注册成功后立刻按 6.1 第 1 点枚举一遍窗口。

### 7.2 吸附后校验（S2）

设置完窗口位置后，在 50、150、400、800、1500 毫秒各回读一次实际位置和大小：

- 误差在 2 pt 以内：通过。
- 超出误差，并且用户在这段时间没有按下鼠标操作这个窗口：重新设置，最多 3 次。回读点按第一次设置的时间算，重新设置不会让校验期变长；在最后一个回读点上重新设置的，再等 150 毫秒确认一次。
- 3 次后仍不一致：接受实际结果，把窗口标为 `unsnapped`，记一条日志，写明目标和实际边框。
- 超出误差，但上次设置以来用户在窗口的目标边框或实际边框里按下过鼠标：停止校验，标为 `unsnapped`，不和用户抢。按下记录在 `MouseActivity` 里，来源是 `EventTap` 的鼠标按下事件。
- 回读失败（例如应用超时）：跳过这一次，等下一个回读点。

状态机是 `SplittedCore` 里的 `SnapVerifier`，有单元测试。

这解决的是应用在窗口出现后自己恢复上次位置、覆盖吸附结果的问题，常见于 Electron 应用和会记住窗口位置的应用。

### 7.3 定期对账（S3）

`Reconciler` 每 2 秒读一次屏幕上的窗口列表，和 `WindowRegistry` 比对：

- 当前桌面上可见、层级为 0、不小于 50 × 50 pt、登记里没有的普通应用窗口：让该应用的连接枚举一遍窗口并补登记，按新窗口规则处理。其中的新窗口记一条 `window.notificationMissed`，这条日志的数量是衡量监听可靠性的指标。连续 3 次都在辅助功能接口里找不到的窗口（应用的隐形辅助窗口之类）不再查找，直到它从列表里消失。
- 登记里有、但完整窗口列表（包括其他桌面和最小化的窗口）里已经没有的窗口：再读一次它的 AX 属性，返回“元素无效”才删除。
- 有可见窗口、但还没跟踪的普通应用：开始跟踪。

窗口列表的读取成本低，2 秒一次对 CPU 的影响可以忽略。

### 7.4 事件监听自愈（S4）

- 事件监听回调收到 `tapDisabledByTimeout` 或 `tapDisabledByUserInput` 时，立即重新启用。实测用 `CGEvent.tapEnable` 停用监听，回调也会收到 `tapDisabledByUserInput`。
- 另有一个每秒一次的看门狗检查监听是否仍启用，不是就重新启用；监听对象失效了就重建。监听线程的运行循环只有这一个输入源，监听失效后线程随之结束。
- 监听运行在独立线程上，回调里只做最少的工作，把事件转发给主线程，避免主线程繁忙导致系统判定超时而停用监听。

### 7.5 系统状态变化（S5）

收到下列通知时，执行一次“重建”：重新检查权限，必要时重建事件监听，刷新显示器列表和浮层面板，重新校验每个应用的监听，最后做一次完整对账。

- 睡眠唤醒、屏幕唤醒
- 锁屏后解锁、切换用户后回来
- 显示器插拔、分辨率或排列变化
- 切换桌面（只刷新占用，不重建监听）

### 7.6 隔离无响应的应用（S6）

辅助功能调用是同步的跨进程请求，目标应用卡住时调用方也会被卡住。因此：

- 每个应用一个 `AppConnection` actor，它的执行器是这个应用独占的串行队列，所有对它的辅助功能调用都在这个队列上执行，主线程从不直接调用。`AXObserver` 的回调在主线程上触发，只把通知按到达顺序转进连接的收件箱。
- 每个应用的 AX 元素设置 0.5 秒的消息超时（`AXUIElementSetMessagingTimeout`），系统级元素也设一次作为全局默认值。
- 一个应用连续超时 3 次，暂停对它的操作 10 秒并记日志。注册重试期间的超时不计数：刚启动的应用本来就常常超时，暂停它会错过首个窗口。

### 7.7 权限与签名（S7）

macOS 按代码签名的“指定要求”（designated requirement）记录辅助功能授权。

- **问题**：Xcode 默认的“本地运行签名”（ad-hoc）每次编译都会产生不同的签名，系统把每个新版本都当成新应用，授权随之失效。这正是“每次升级后就不灵”的常见原因之一。
- **开发阶段**：用 Xcode 的 Apple Development 证书签名（免费 Apple ID 即可），或者在“钥匙串访问”里创建一个固定的自签名代码签名证书。只要证书不变，重新编译后授权保持有效。
- **发布阶段**：有 Apple 开发者账号时用 Developer ID 签名并公证；没有时，发布说明里让用户自行编译，或说明首次需要手动授权。
- **授权检测**：启动时用 `AXIsProcessTrustedWithOptions` 检查并弹出系统提示；没授权就每秒检查一次，授权后自动开始工作，不需要重启。运行中任何辅助功能调用返回 `kAXErrorAPIDisabled`，立即停用所有窗口操作，回到引导界面。
- **授权记录损坏时**：引导界面提供恢复说明，即在终端执行 `tccutil reset Accessibility <bundle id>` 后重新授权。

### 7.8 诊断日志（S8）

每条日志一行，包含时间、事件类型、应用 bundle id、进程号、窗口编号、结果和辅助功能错误码，格式是 `时间 级别 事件 键=值 …`，例如 `2026-12-03T23:41:05.125+08:00 INFO window.discovered bundle=com.apple.Notes pid=812 window=3889 source=enumeration new=true standard=true`。行格式和按大小轮转的日志文件（`DiagnosticLine`、`RotatingLogFile`）放在 `SplittedCore` 里以便测试。窗口移动、改大小和原始 AX 通知是 debug 级别，只进系统日志。至少覆盖：

- 监听注册的每次尝试和结果
- 每次新窗口判定（为什么处理或不处理）
- 每次吸附的目标边框、实际边框和重试次数
- 对账补登记
- 事件监听被停用和恢复
- 权限状态变化

菜单栏“打开诊断日志”直接在 Finder 中定位到日志文件。用户报告问题时附上这个文件即可。

## 8. 风险与对策

### 8.1 私有 API `_AXUIElementGetWindow`

把 AX 窗口元素对应到窗口编号，系统没有公开接口。`_AXUIElementGetWindow` 是私有函数，但已经存在十多年，Rectangle、AltTab 等开源窗口工具长期在用。

- 通过 `dlsym` 动态查找，而不是直接链接，找不到也不会导致启动崩溃。
- 找不到时退回到“进程号、边框、标题”三项匹配窗口列表的方式，准确度略低但可用。
- 除此之外 1.0 不使用其他私有 API。每个桌面独立布局所需的桌面编号接口放到 P2 再评估。

### 8.2 其他风险

| 风险 | 影响 | 对策 |
| --- | --- | --- |
| 应用限制窗口尺寸（字符网格、最小尺寸） | 填不满分区 | 按 PRD 4.2 的特殊窗口规则处理，不算失败，不反复重试 |
| 原生全屏和台前调度 | 窗口位置由系统管理，设置无效或行为怪异 | 全屏窗口一律跳过；检测到台前调度开启时在菜单栏提示 |
| 密码输入框激活安全输入 | 全局按键监听暂停 | Option 改从鼠标事件读取，受影响的只有 Esc |
| macOS 15 起系统自带窗口平铺：拖到屏幕边缘、或拖动时按住 Option 会显示系统的平铺预览 | 跨区松手后系统可能再把窗口平铺一次，和吸附结果打架 | 待实测。吸附后的校验期会把被改掉的位置重新设置回去；如果仍冲突，在说明里建议关掉“系统设置 → 桌面与程序坞”里的两项平铺开关 |
| 系统升级改变辅助功能行为 | 某类应用失灵 | 测试矩阵在每个大版本的测试版上回归一遍；诊断日志帮助定位 |
| 多显示器坐标换算出错 | 窗口跑到错误位置 | 换算集中在一处，用多种显示器排列的单元测试覆盖 |

## 9. 实现里程碑

先打稳定性的地基，再做界面。开发期间布局可以先手写 JSON，所以布局编辑器放在后面。

| 里程碑 | 内容 | 完成标志 |
| --- | --- | --- |
| M0 工程骨架 | Xcode 工程、`SplittedCore` 包、固定证书签名、菜单栏图标、权限引导 | 授权后重新编译三次，授权仍然有效 |
| M1 核心逻辑 | `ZoneEngine`、`LayoutEditing`、存储格式与迁移，全部单元测试 | `swift test` 全部通过，覆盖 PRD 里的所有分区规则 |
| M2 窗口跟踪 | `WorkspaceMonitor`、`AXObserverHub`（含重试）、`Reconciler`、`WindowRegistry`、诊断日志 | 测试矩阵每个应用冷启动 50 次，日志里每个首窗口都被发现 |
| M3 自动归位 | `WindowMover`（含校验期）、`AutoPlacer`，使用手写的布局文件 | 通过 PRD 4.4 和 4.5 的验收标准 |
| M4 拖动吸附 | `EventTap`、`DragSession`、`ZoneOverlay`、Option 跨区 | 通过 PRD 4.2 和 4.3 的验收标准 |
| M5 布局编辑器 | 编辑器界面、模板、优先级设置 | 通过 PRD 4.1 的验收标准 |
| M6 发布准备 | 设置窗口、排除名单、开机自启、睡眠唤醒和显示器插拔的自愈、完整测试矩阵 | PRD 4.6 和 4.7 全部通过，作者日常使用两周无需“再拖一次” |
