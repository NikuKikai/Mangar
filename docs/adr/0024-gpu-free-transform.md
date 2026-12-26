# ADR 0024：GPU 自由变换（仿射与透视）

- 日期：2026-12-26
- 状态：已实施

## 决策

1. **单应性矩阵模型（`FreeTransformState` / `FreeTransformMath`）**
   - 以图层局部坐标下的四个角点表示当前变换，统一支持平移、四角/四边缩放（按住 Shift 锁定比例）、旋转、水平/垂直翻转，以及透视模式下的独立四角变形。
   - 通过 `unitSquareToQuad` 求解 3×3 投影单应性矩阵并求逆，将目标画布像素精确映射到源内容归一化 UV。

2. **交互预览与确认写回分离（`MetalCanvasRenderer`）**
   - 进入自由变换时，通过 `freeTransformPackTile` 将源图层（或当前选区连续覆盖率抠出的区域）打包为只读源纹理，选区模式下同时生成挖空后的基底图块。
   - 交互拖拽期间不分配新图块、不修改已提交数据，在 `composeGroup` 中直接以 `freeTransformPreviewFragment` 按逆单应性矩阵实时采样预览，避免多次重采样累积模糊。
   - 确认提交时通过 `freeTransformResampleTile` 一次性高质量重采样写回目标稀疏图块，并将所有受影响 `TileKey` 的前后版本打包进单个 `GPUTransactionCommand` 提交历史与后台归档。

3. **入口、组合键与约束（`EditorWorkspace` / `FreeTransformOverlay` / `CanvasSurface`）**
   - 顶部工具栏左侧提供自定义自由变换图标入口（快捷键 `⌘T`），激活后右侧显示模式滑动选择器（等比 / 自由 / 透视，默认等比）、二维绝对比例微调摇杆、水平/垂直翻转、重置、取消与确认按钮。
   - 交互期由 `CanvasSurface` 统一分发：Apple Pencil 控制变换手柄与平移，双指手势仍正常执行视口缩放、平移与旋转；组合键遵循 Photoshop / CSP 习惯（`⇧` 等比切换 / 15° 旋转吸附 / 45° 轴向平移、`⌥` 中心对称缩放、`⌘` 临时单角透视）。
   - 有选区时操作框包裹整个选区外接矩形，确认时同步重采样选区并随 `GPUTransactionCommand` 一并支持撤销/重做；变换期间在 `EditorSession` 逻辑层禁止选区变更与插件提交。

## 验证

- `Tests/BrushEngine/FreeTransformChecks.swift` 验证平移、旋转、翻转与四角透视单应性映射精度。
- 通过 `Tests/Localization/check.py` 与 iOS 构建验证。
