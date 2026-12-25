# ADR 0023：可停靠工作区布局与面板停靠策略

- 日期：2026-12-24
- 状态：已实施

## 背景

此前 `EditorWorkspace` 使用固定 `HStack` 将工具栏固定在左侧、导航与图层面板固定在右侧、修饰键面板固定在左下角浮层。随着面板数量增加以及不同握持习惯（如左手/右手、横竖屏空间分配）的需求，工作区需要支持专业绘图软件常见的面板拖出浮动、边缘停靠、同列分栏与标签页并置能力。

## 决策

1. **纯数据布局模型与策略表（`WorkspaceDockLayout`）**
   - 工作区由四个边缘槽位（`leading`、`trailing`、`top`、`bottom`，每个槽位包含若干 `DockColumn`，每列包含若干按权重分配长度的 `DockGroup`）、按 Z 序排列的浮动面板（`floating`）以及隐藏面板集合（`hidden`）组成。
   - 每种 `WorkspacePanelID` 通过 `DockPanelPolicy` 声明允许的停靠行为：`edges`（允许停靠的边缘集合）、`canFloat`、`canTab`（是否可与其他面板合并为标签页）、`sharesColumn`（是否可与其他面板同列上下/左右分栏）、`canClose`、`compactHeader`、以及侧边列/上下条的厚度与长度范围。
   - 例如：图层面板（`.layers`）仅允许 `.leading` / `.trailing` 停靠，禁止停靠在上方或下方；工具栏（`.tools`）固定宽度 40pt、不可合并标签页、不可同列分栏、不可关闭；导航面板（`.navigator`）允许四边停靠、分栏与标签页合并；修饰键面板（`.modifierKeys`）允许左/右/底停靠与角落吸附浮动，并保留贴角圆角与对相邻停靠列的避让。

2. **拖拽落点解析与视觉指示器（`WorkspaceDockView`）**
   - 拖拽面板标题栏（整组）或单个标签页（拆出单面板）时，仅展示符合当前拖拽面板合并策略的停靠指示器（新列、同列前后分栏、标签页并置），未命中指示器则拖出为浮动面板并在靠近边界时自动吸附。
   - 停靠列与分栏之间提供分隔拖拽条调整宽度/高度比例；可缩放的浮动面板右下角提供缩放手柄。
   - 遵循 `immediateUI()` 与 `ImmediateButtonStyle()`，无隐式动画。

3. **持久化与自修复**
   - 布局以 JSON 持久化到 `UserDefaults`（`WorkspaceDockStore`），加载时调用 `normalize()` 清理不符合当前策略或重复/缺失的面板。
   - 应用菜单提供可关闭面板的显示/隐藏开关与“重置面板布局”入口。

## 验证

- `Tests/BrushEngine/DockLayoutChecks.swift` 覆盖默认几何、贴角避让、按策略过滤停靠指示器、跨列/分栏/标签页移动、浮动吸附、隐藏/恢复以及策略违规布局的自修复。
- 通过 `Tests/Localization/check.py` 与 iOS 设备目标构建验证。
