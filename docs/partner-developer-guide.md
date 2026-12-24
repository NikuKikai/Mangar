# Mangar Partner Developer Guide

[English](partner-developer-guide.md) · [简体中文](partner-developer-guide.zh.md) · [日本語](partner-developer-guide.ja.md)

Mangar is an iPad manga drawing app designed for Apple Pencil. Artists can keep editing their line art, colors, screentones, and finished pages in the same project. Book projects support print dimensions, bleed, and facing pages. Unrestricted canvases allow artwork to extend beyond the initial frame. Plugins bring tools such as coloring, line art processing, and retouching into this workflow.

## Try the workflow

1. Open `Mangar.xcodeproj` in Xcode and follow the development guide to run it on an iPad. Use Apple Pencil to try drawing, selections, and layer masks, then switch between pages.
2. Select a raster layer with artwork and open **App Menu → Native Plugins**. Compare the grayscale input and output previews. Accept the result, inspect the new layer, then try Undo, Redo, and reopening the saved project.
3. Pick a small scenario close to your algorithm, such as coloring line art with a reference image. List the inputs, outputs, and interaction it needs, and check the integration map for the matching APIs.

[Build and signing guide](development.md) · [Feature guide](features.md) · [Plugin integration map](plugin-integration-map.md)

## Fit the artist's workflow

- Keep results editable. Coloring, retouching, and generated elements often fit on a separate layer or a group of layers. A local correction can write to a defined region. Artists review the result and accept the whole edit as one Undo step.
- Choose the input that matches the operation. Read raster layers for raw line art and use the page composite for the rendered page. Decide what roles the selection and layer mask play. The host applies frozen selection coverage when writing the result.
- Match the trigger to the cost. Plugins run manually by default. The built-in grayscale filter opts into automatic previews. A plugin can supply a separate lightweight preview stage and reserve **Generate** for operations that upload artwork, take time, or may incur charges.
- Test on representative artwork. Include transparent backgrounds, translucent strokes, masks, selections, multiple layers, and a large canvas. Measure memory and latency on the target iPad using the actual model or service.

## Work together

Link a Swift Package into the full app. Provide your typed settings, SwiftUI view, and factories through `NativePluginContribution` from the `MangarPluginUI` product. Both teams can coordinate directly as implementation questions come up. Keep algorithms, models, service calls, and specialized UI in the partner module. Bring a concrete use case when you need new document access or editing operations, so both teams can decide what belongs in the shared interface.

Plugins can connect to a partner service. Mangar currently has no backend. For online features, agree on when artwork is uploaded, which data is sent, and how remote cancellation and failures are communicated. Document Undo restores edits on the page. The service manages remote jobs and charges.
