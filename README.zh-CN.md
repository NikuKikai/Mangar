# Mangar

[English](README.md) · **简体中文** · [日本語](README.ja.md)

Mangar 是一款 iPad 漫画绘画应用，使用 SwiftUI 和 Metal 构建，支持稀疏图块存储、GPU 笔刷和 GPU 图层合成。

## 交互与预览

### 滑动选工具

从笔刷按钮向右滑开菜单，保持接触并移到想用的笔刷，松手即可选中。整个过程是一次连续手势。

![从笔刷按钮向右滑开菜单，移到目标笔刷，松手选中。](docs/images/readme/slide-to-select.png)

### 无限画布

图中的笔画绘制在无限画布上，视口起点为 `(-126000, -85000)`。标尺显示对应的画布坐标。

![蓝色、灰色和红色笔画，横轴标尺约为 −126,000，纵轴标尺约为 −85,000。](docs/images/readme/unlimited-canvas.jpg)

### 3D 书页预览

书页弯曲和翻动时，预览会沿用画稿透明区域形成的轮廓。图中展示对开和翻页中的两个状态，画稿来自 [NikuKikai 的《Q》](https://nikukikai.art/Q/?lang=jpn)第 5–8 页。

![《Q》的圆形对开和翻页中的画面，展示弧形纸边随页面一起弯曲。](docs/images/readme/irregular-paper-3d.jpg)

## 功能

- **工程与页面**支持书籍和无限画布工程、独立页面文件、页面卡片、对开排版及页面合并与拆分。
- **绘画**提供铅笔、G 笔、针管笔、二值笔、油画笔、水彩笔和橡皮擦，支持笔尖素材、参数随机化，以及压感、速度和倾斜响应曲线。
- **图层与选区**支持图层文件夹、混合模式、单通道蒙版、网点与调整曲线。矩形和套索选区保留连续覆盖率。
- **导航与预览**提供导航、标尺、透明对页与反面参考、书页和球面 3D 预览，以及平面页面的图层视差。
- **原生插件**支持 GPU 图块及区域处理、直接 GPU 预览、批量文档编辑和撤销／重做，并提供独立 SDK 和灰度示例。
- **存储与导出**采用 LZFSE 无损压缩、增量原子保存和透明合成缓存，支持 PNG 导出。
- **语言**支持简体中文、日文和英文，可跟随系统，也可在应用设置中选择。

详细行为和限制见[功能说明](docs/features.md)。

## 构建与运行

需要支持 Metal 且运行 iPadOS 17 或更高版本的 iPad，以及安装了 iPadOS SDK 的 Xcode。画布绘画工具使用 Apple Pencil。

用 Xcode 打开 `Mangar.xcodeproj`。在真机上运行前，在 Git 忽略的 `Config/Signing.local.xcconfig` 中设置开发团队和 Bundle ID，然后选择设备并运行应用。

签名配置、命令行构建和测试见[开发指南](docs/development.md)。

## 文档

- [文档索引](docs/README.md)
- [功能说明](docs/features.md)
- [开发指南](docs/development.md)
- [合作开发者指南](docs/partner-developer-guide.zh.md)
- [插件架构与扩展索引](docs/plugin-integration-map.md)（英文）
- [原生插件执行流程与样例](docs/native-plugin-execution-plan.md)
- [架构决策记录](docs/README.md#架构决策记录)

## 第三方组件与素材

- [平头油画笔素材（David Revoy，CC0）](docs/third-party/oil-flat-chisel.md)
- [光谱颜料混色（Spectral.js，MIT）](docs/third-party/spectral-mixing.md)
