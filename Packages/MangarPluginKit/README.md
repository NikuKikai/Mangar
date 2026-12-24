# Mangar 原生插件 SDK

独立 Swift Package，支持 iOS 17+ / macOS 14+。第三方插件随完整 App 编译发布，可使用 Metal、MPS、Core ML 或自有网络服务。默认接口是 `NativeGPUImagePlugin`，无需依赖编辑器内部类型。

```swift
func process(_ input: PluginGPUInput, context: PluginGPUContext,
             progress: @escaping PluginProgress) async throws -> PluginGPUResult {
    let source = try await context.requestImage(
        .layer(id: input.source.layerID, target: .content, region: nil))
    try await context.publishPreviewInput(source)
    // 使用 readTile / readRegion 读取 GPU 输入；在输出构建器内执行算法。
    // 输出 finish 后不可修改。这里演示直接复用不可变输入。
    return PluginGPUResult(source: input.source, label: "Copy", edits: [
        .createRasterLayer(id: UUID(), properties: PluginNewLayerProperties(name: "Copy"), image: source)
    ])
}
```

需要向编辑器提供参数界面时，插件模块可以额外依赖 `MangarPluginUI`，导出 `NativePluginContribution`。宿主登记贡献即可。贡献包含自己的配置类型、SwiftUI 设置和生成工厂。可选 `NativeGPUPreviewPlugin` 阶段只返回 GPU 图像，正式生成才产生编辑提案。

独立的 `GrayscalePluginUI` 模块展示了公开贡献接口的完整用法。

真正的 compute 编码见 `Sources/GrayscalePlugin/GrayscalePlugin.swift`；跨图块 halo 和多输入算法见 `Tests/GrayscalePluginTests/GPUInterfaceTests.swift`。所有这些消费者使用同一公开接口。

SDK 提供稀疏 GPU 图块、区域与 halo、R8 蒙版、真实合成请求、资源预算、取消、错误传播和批量文档提案。宿主负责选区、权限、来源校验、直接 Metal 预览、原子发布与 Undo/Redo。前台不要求像素导出或压缩，历史后台归档；未驻留输入仍需加载上传。

用 `input.pageBounds` 查询有限页面的范围，或用 `context.layerBounds(id:target:)` 读取图层局部坐标下的非默认像素边界，再请求需要的区域。`exportCPU` 和 `uploadCPU` 提供显式像素转换。CPU 导出支持指定处理区域与边缘采样模式，结果可以用自己的有效原点和尺寸重新导入。`NativeCPUImagePlugin`（旧名称 `NativeImagePlugin`）提供显式 CPU 适配，命令行 PNG 演示和比较基准使用这一入口。

原生代码可信，输入纹理的只读及封存约定不是安全沙箱。框架的额外 GPU 分配应使用 `reserveExternalAllocation` 计入预算；全部任务遵守取消和 GPU 完成的所有权约定。

完整接入、坐标约定、限额、历史和验证命令见[执行流程](../../docs/native-plugin-execution-plan.md)及 [ADR 0022](../../docs/adr/0022-gpu-plugin-resources-and-history.md)。

```sh
swift test --package-path Packages/MangarPluginKit --scratch-path /tmp/mangar-plugin-kit-build
swift run --package-path Packages/MangarPluginKit --scratch-path /tmp/mangar-plugin-kit-build \
  mangar-plugin-demo /tmp/mangar-plugin-demo
```
