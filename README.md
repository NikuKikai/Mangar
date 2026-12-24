# Mangar

**English** · [简体中文](README.zh-CN.md) · [日本語](README.ja.md)

A manga drawing app for iPad, built with SwiftUI and Metal, with sparse tile storage, GPU brushes, and GPU layer compositing.

## Interaction and Previews

### Slide to select

Drag right from the brush button, move to the brush you want, then lift to select it. The entire sequence is one continuous gesture.

![Slide to select a brush. Drag right from the tool button, move to the desired brush, then lift to select it.](docs/images/readme/slide-to-select.png)

### Unrestricted canvas

These strokes were rendered on an unrestricted canvas in a viewport starting at `(-126000, -85000)`. The rulers show the corresponding canvas coordinates.

![Blue, gray, and red brush strokes with ruler ticks around −126,000 on the horizontal axis and −85,000 on the vertical axis.](docs/images/readme/unlimited-canvas.jpg)

### 3D book preview

The preview follows the artwork’s transparent outline as the sheet bends and turns. Shown here are an open spread and a page mid-turn, using pages 5–8 of [Q by NikuKikai](https://nikukikai.art/Q/?lang=jpn).

![An open circular manga spread and a mid-turn view of the same book, showing how the curved paper edge follows the page.](docs/images/readme/irregular-paper-3d.jpg)

## Features

- **Projects and pages:** Book and unrestricted canvas projects, separate page files, page cards, facing-page layouts, and page merging and splitting.
- **Drawing:** Pencil, G-pen, fineliner, binary pen, oil, watercolor, and eraser tools; brush tip assets, randomized parameters, and pressure, speed, and tilt response curves.
- **Layers and selections:** Layer folders, blend modes, single-channel masks, screentones, adjustment curves, and rectangle and lasso selections that preserve continuous coverage.
- **Views:** Navigation, rulers, transparent facing-page and reverse-side references, book and spherical 3D previews, and layer parallax on flat pages.
- **Native plugins:** GPU tile and region processing, direct GPU previews, batch document edits, and Undo/Redo, with an independent SDK and a grayscale example.
- **Storage and export:** Lossless LZFSE compression, incremental atomic saves, transparent compositing caches, and PNG export.
- **Languages:** Simplified Chinese, Japanese, and English; follow the system language or choose one in app settings.

See the [feature guide](docs/features.md) for detailed behavior and limitations.

## Build and Run

Requires a Metal-capable iPad running iPadOS 17 or later, and Xcode with the iPadOS SDK installed. Canvas drawing tools use Apple Pencil input.

Open `Mangar.xcodeproj` in Xcode. Before running on a physical device, configure your development team and bundle identifier in the Git-ignored `Config/Signing.local.xcconfig`, select the device, and run the app.

See the [development guide](docs/development.md) for signing configuration, command-line builds, and tests.

## Documentation

- [Documentation index](docs/README.md)
- [Feature guide](docs/features.md)
- [Development guide](docs/development.md)
- [Partner developer guide](docs/partner-developer-guide.md)
- [Plugin architecture and extension map for developers and agents](docs/plugin-integration-map.md)
- [Native plugin architecture and integration](docs/native-plugin-execution-plan.md)
- [Architecture decision records](docs/README.md#架构决策记录)

## Third-Party Components and Assets

- [Flat oil brush assets: David Revoy, CC0](docs/third-party/oil-flat-chisel.md)
- [Spectral pigment mixing: Spectral.js, MIT](docs/third-party/spectral-mixing.md)
