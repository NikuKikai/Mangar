#!/bin/zsh
set -eu
root="${0:A:h:h:h}"
scratch=$(mktemp -d /tmp/mangar-brush-check.XXXXXX)
trap 'rm -rf "$scratch"' EXIT
cd "$root"
xcrun clang -O2 -c Packages/MangarPluginKit/Sources/MangarImagePrimitives/ImagePrimitives.c \
  -I Packages/MangarPluginKit/Sources/MangarImagePrimitives/include -o "$scratch/image-primitives.o"
xcrun swiftc -parse-as-library -swift-version 5 \
  -I Packages/MangarPluginKit/Sources/MangarImagePrimitives/include "$scratch/image-primitives.o" \
  Mangar/Localization/AppLanguage.swift Mangar/Localization/L10n.swift Mangar/Storage/ProjectStore.swift Mangar/Storage/TileCodec.swift Mangar/Storage/PageRenderCache.swift Mangar/Storage/CanvasTileArchive.swift Mangar/Editor/CanvasBoundary.swift Mangar/Editor/LayerParallax.swift Mangar/Editor/PageSurface.swift Mangar/Editor/DocumentModel.swift Mangar/Editor/GPUHistory.swift Mangar/Editor/LayerShape.swift Mangar/Editor/LayerCurveEffect.swift Mangar/Editor/BucketFill.swift \
  Mangar/Editor/PageConversion.swift Mangar/Editor/PageArrangement.swift Mangar/Editor/PressureCurve.swift Mangar/Editor/ModifierKeyHoldState.swift Mangar/Editor/BrushSizeDrag.swift Mangar/Editor/WorkspaceDockLayout.swift Mangar/Editor/FreeTransform.swift Mangar/Editor/DrawingGuide.swift \
  Mangar/Editor/AppToolPreferences.swift Mangar/Rendering/CanvasViewportGeometry.swift Mangar/Rendering/CanvasTileIndex.swift Mangar/Rendering/CanvasTileLOD.swift Mangar/Rendering/PolygonMaskRasterizer.swift Mangar/Rendering/SelectionSnapshot.swift Mangar/Rendering/LayerSelectionProjection.swift Mangar/Rendering/PageReferenceTexture.swift Mangar/Rendering/PageRenderTexture.swift Mangar/Rendering/TileContentTracker.swift \
  Mangar/Brushes/Model/*.swift Mangar/Brushes/Presets/*.swift \
  Mangar/Brushes/Resources/*.swift Mangar/Brushes/GPU/*.swift Mangar/Brushes/Runtime/MetalBrushEngine.swift Mangar/Brushes/Runtime/BrushChangeTracker.swift \
  Mangar/Preview3D/Model/*.swift Mangar/Preview3D/Rendering/BookSpineMesh.swift Mangar/Preview3D/Rendering/BookShaders.swift Mangar/Preview3D/Rendering/MetalBookRenderer.swift Mangar/Preview3D/Rendering/MetalSphereRenderer.swift Tests/BrushEngine/BookPreviewChecks.swift Tests/BrushEngine/SpherePreviewChecks.swift Tests/BrushEngine/FacingPageChecks.swift Tests/BrushEngine/PageRenderCacheChecks.swift Tests/BrushEngine/ParallaxChecks.swift Tests/BrushEngine/DockLayoutChecks.swift Tests/BrushEngine/FreeTransformChecks.swift Tests/BrushEngine/DrawingGuideChecks.swift \
  Tests/BrushEngine/main.swift -o "$scratch/check"
"$scratch/check" "$root"
