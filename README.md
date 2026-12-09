# Mangar

A manga drawing app for iPad, built with SwiftUI and Metal, with sparse tile storage, GPU brushes, and GPU layer compositing.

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
- [Native plugin architecture and integration](docs/native-plugin-execution-plan.md)
- [Architecture decision records](docs/README.md#架构决策记录)

## Third-Party Components and Assets

- [Flat oil brush assets: David Revoy, CC0](docs/third-party/oil-flat-chisel.md)
- [Spectral pigment mixing: Spectral.js, MIT](docs/third-party/spectral-mixing.md)
