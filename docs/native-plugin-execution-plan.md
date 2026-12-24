# 原生插件执行流程与样例

当前主路径为通用 GPU 插件接口，设计决策见 [ADR 0022](adr/0022-gpu-plugin-resources-and-history.md)。第三方公司提供 Swift Package 或兼容 XCFramework，由集成方链接到完整 App 发布；插件可连接自己的服务，Mangar 不新增后端。

## 执行流程

1. 插件模块通过 `MangarPluginUI` 提供 `NativePluginContribution`，包含工厂、有类型的配置和 SwiftUI 参数视图，宿主在 `NativePluginRegistry` 登记。默认手动执行，快速滤镜可选择自动预览。若提供独立预览阶段，自动刷新只返回预览图，正式生成由用户触发。
2. 开始运行时捕获来源 token、图层描述、选区、有限页面边界和坐标偏移。插件可先查询图层像素边界，再按需请求输入图像。
3. 插件实现 `NativeGPUImagePlugin.process`，使用上下文获取 GPU 图块、区域或页面合成。任意 Metal / MPS / Core ML 适配算法均可在这一边界内工作。
4. 插件用独立输出构建器写纹理并 `finish`。GPU 校验及元数据归约完成后得到不可变结果，返回批量编辑提案。
5. 宿主在影子文档上验证整批结果，处理连续区域合并与冻结选区。输入、输出直接通过 Metal 绘制到面板；关闭丢弃结果，参数变化取消旧任务并复用有效输入。
6. 接受时复查来源、当前目标与交互状态。一次发布受影响图块的版本引用、图层栈和历史，不等待像素读回或压缩。
7. 后台归档历史版本并释放历史 GPU 引用。Undo/Redo 切换图块版本，不调用插件、模型或网络；保存只记录已接受的结果。

## 第三方开发者接口

| 需求 | 公开入口 |
| --- | --- |
| 多图层 / 蒙版输入 | `requestImage(.layer(...))` |
| 决定处理范围 | `PluginGPUInput.pageBounds`、`selectionBounds`、`context.layerBounds(id:target:)` |
| 页面合成 | `requestImage(.composite(region:))` |
| 选区 | `.selection` / `.selectionTranslated`，宿主也统一约束结果写入 |
| 稀疏图块 / 零拷贝读取 | `readOnlyTiles` / `readTile` |
| 邻域滤镜、分块推理 | `readRegion` 的 ROI、halo、透明或 clamp 边界 |
| 任意 GPU 算法 | `device`、`pipeline`、`submit`，以及 `importTexture` |
| 输出 | `makeOutput` → `tile` → `finish` |
| 网络或 CPU 依赖 | 显式 `exportCPU` / `uploadCPU`，由插件选择编码与服务 |
| 多结果与文档编辑 | `PluginGPUResult`：文件夹、图层、内容 / 蒙版写入、属性、删除 |
| 资源与任务 | 限额、计数器、外部分配 lease、取消、GPU 错误传播 |

RGBA8 采用 sRGB 编码及预乘 alpha，蒙版是 R8 覆盖率。图层像素使用图层局部坐标，允许负数；页面合成使用页面坐标及正常导出视角，包含图层显示效果，不包含视口缩放、旋转及视差相机偏移。新图层可以独立指定父节点、插入位置、视差深度、混合模式、不透明度与蒙版，宿主据此投影冻结选区。

`layerBounds` 查询非默认像素所在区域，不加载图块像素。空层返回 `nil`，纯默认白色蒙版也返回 `nil`。旧图块缺少精确边界时按完整图块计入。GPU 区域读取和 CPU 导出使用同一套边界规则。透明模式在图像外补零，clamp 模式取最近的边缘像素，图像内缺失的图块仍用表面的默认值。

原生模块必须遵守只读输入和封存后不可修改的约定；该 SDK 不是恶意原生代码沙箱。`submit` 内只编码，不提交 / 保留 command buffer。使用外部框架时，应保留输入视图和分配 lease 至 GPU 完成。默认受管理预算 256 MiB，单次聚合区域最多 16,777,216 像素；CPU 导出最多 64 MiB。非驻留磁盘输入需要解压和上传，计数器将它与插件显式 CPU 传输分开记录。

## 样例与边界

灰度插件是公开 SDK 的普通消费者，宿主没有灰度专用分支。`GPUInterfaceTests` 中另有独立邻域模糊、多输入插件，验证接口不依赖样例的逐像素算法。

在应用菜单打开「原生插件」，选择有内容的栅格图层，面板自动生成处理前后预览。参数更新有短暂防抖；接受后创建结果图层。原始图层输入不包含其他图层与显示效果，需要最终画面时由插件明确请求 composite。预览显示提案的第一个最终图像表面，并非整个批量结果的合成。

| 位置 | 职责 |
| --- | --- |
| `Packages/MangarPluginKit/Sources/MangarPluginSDK/GPU` | 通用协议、不可变资源、GPU 操作、限额 |
| `Packages/MangarPluginKit/Sources/GrayscalePlugin` | 独立原生样例 |
| `Mangar/Plugins/NativePluginRegistry.swift` | 注册与参数界面 |
| `Mangar/Plugins/NativePluginController.swift` | 异步任务、缓存、进度与接受 / 取消 |
| `Mangar/Plugins/PluginGPUPreview.swift` | 直接 Metal 预览 |
| `Mangar/Plugins/GPUPluginHost.swift` | 提案验证、表面合并、图层与选区适配 |
| `Mangar/Editor/GPUHistory.swift` | COW 图块版本、后台归档 |
| `Mangar/Rendering/MetalCanvasRenderer.swift` | GPU 输入、真实合成与受影响图块发布 |

旧 `NativeImagePlugin` 是显式 CPU 适配器的兼容名称；编辑器内置注册使用 GPU 工厂。命令行 PNG 演示与旧算法比较基准故意使用 CPU 导入 / 导出，不能用它代表编辑器主路径的开销。

历史维持最近 48 条、图像资源 128 MiB 的折叠预算、切页和重开清空；不扩展页面操作撤销范围。GPU Undo/Redo 只更新受影响图块；混合旧历史需要重放时仍有独立准备过程。历史归档异步，显式工程保存维持现有入口。上传和服务扣费不属于文档撤销。

## 验证命令

需完整 Xcode；必要时前缀 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`。

```sh
swift test --package-path Packages/MangarPluginKit --scratch-path /tmp/mangar-plugin-kit-build
xcodebuild -project Mangar.xcodeproj -scheme Mangar -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' \
  -derivedDataPath /tmp/mangar-plugin-derived CODE_SIGNING_ALLOWED=NO test
Tests/BrushEngine/run.sh
python3 Tests/Localization/check.py
```

`PluginHostTests/test4096ImagePreviewAndCommitPerformance` 使用未缩小的 4096×4096 不透明随机 RGB，分别计时首次预览、含 250 ms 防抖的调参和接受，并断言前台没有隐式像素 CPU 读回 / 导入。首次预览包含磁盘输入加载和 shader 冷启动；后续复用输入与 pipeline。

模拟器数据只用于回归，不能替代真机峰值内存、Pencil 交互、低内存设备、长任务与前后台切换验收。

## 本机回归结果

2026-12-09 的 Debug iPad 模拟器测试，4096×4096 随机 RGB：首次完整预览约 404 ms，调参约 307 ms（含 250 ms 防抖），接受约 5.5 ms。SDK 前台像素读回与显式上传均为 0，历史准备计时为 0；冷输入磁盘加载单独计入存储上传，不与上述计数混淆。后台历史归档仍会读回已完成纹理并压缩。

12 项独立包测试、26 项宿主测试及现有 GPU 画笔回归通过。截图确认 Metal 处理前后预览有内容、接受按钮可用。上述结果为本机单次复现，不承诺真机同等速度。
