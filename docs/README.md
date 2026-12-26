# 文档

- [项目概览](../README.md)
- [功能说明](features.md)：当前功能、交互和限制。
- [开发指南](development.md)：环境、构建、验证与代码结构。
- [合作开发者指南](partner-developer-guide.md)：Mangar 的绘画工作流、插件交互和协作方式（[中文](partner-developer-guide.zh.md) / [日本語](partner-developer-guide.ja.md)）。
- [插件架构与扩展索引](plugin-integration-map.md)：供合作开发者和 agent 定位公开接口、宿主边界与测试入口（英文）。
- [原生插件执行流程与样例](native-plugin-execution-plan.md)：随 App 发布的通用 GPU 插件接口、图块事务与灰度处理样例。

## 架构决策记录

ADR 记录决策提出时的背景、方案及约束，不作为当前功能清单。后续决策可扩展或替代早期方案；具体替代关系在对应文档中注明。

- [ADR 0001 · GPU tile document engine](adr/0001-gpu-document-engine.md)
- [ADR 0002 · 图层混合与拖动属性控件](adr/0002-layer-blending-and-property-interaction.md)
- [ADR 0003 · 套索选区与填充](adr/0003-lasso-selection-and-fill.md)
- [ADR 0004 · 单通道图层蒙版](adr/0004-layer-masks.md)
- [ADR 0005 · 透明色与应用预设色](adr/0005-transparent-color-and-presets.md)
- [ADR 0006 · 通用图形图层](adr/0006-graphic-layers.md)
- [ADR 0007 · 可重放的 GPU 笔刷系统第一版](adr/0007-brush-engine-v1.md)
- [ADR 0008 · 笔尖素材与独立笔刷资源](adr/0008-brush-resources-and-image-tips.md)
- [ADR 0009 · 湿笔、油彩与水彩混色](adr/0009-wet-paint-and-pigment-mixing.md)
- [ADR 0010 · 后续笔刷能力暂缓](adr/0010-deferred-brush-capabilities.md)
- [ADR 0011 · 选区覆盖率观察、闭合填充与图层曲线](adr/0011-selection-inspection-bucket-and-layer-curves.md)
- [ADR 0012 · 中文、日文、英文界面本地化](adr/0012-system-language-localization.md)
- [ADR 0013 · 真实内容边界、空块回收与反选规范化](adr/0013-tile-content-bounds-and-selection-normalization.md)
- [ADR 0014 · 统一稀疏画布与无限制项目](adr/0014-unrestricted-canvas.md)
- [ADR 0015 · 标尺、导航与可见内容提示](adr/0015-viewport-rulers-and-navigation.md)
- [ADR 0016 · 文档三维预览](adr/0016-document-3d-preview.md)
- [ADR 0017 · 页面表面类型与球面预览](adr/0017-spherical-page-surface.md)
- [ADR 0018 · 编辑视图中的对页参考](adr/0018-facing-page-reference.md)
- [ADR 0019 · 透明对页、反面参考与 3D 书页](adr/0019-transparent-page-references.md)
- [ADR 0020 · 普通平面图层视差](adr/0020-layer-parallax.md)
- [ADR 0021 · 随 App 发布的原生图像插件](adr/0021-native-image-plugins.md)

- [ADR 0022 · 通用 GPU 插件资源与图块历史](adr/0022-gpu-plugin-resources-and-history.md)
- [ADR 0023 · 可停靠工作区布局与面板停靠策略](adr/0023-dockable-workspace-layout.md)
- [ADR 0024 · GPU 自由变换（仿射与透视）](adr/0024-gpu-free-transform.md)

## 第三方来源与许可

- [平头油画笔素材](third-party/oil-flat-chisel.md)
- [光谱颜料混色](third-party/spectral-mixing.md)

第三方署名、许可原文及素材来源随对应代码或资源保留。
