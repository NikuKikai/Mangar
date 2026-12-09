import Foundation
import Metal
import CoreGraphics
import MangarPluginSDK

/// All access to the captured selection and offsets is on the main actor. The
/// immutable wrapper crosses the SDK provider's Sendable closure, never mutates.
final class GPUPluginSourceCapture: @unchecked Sendable {
    let source: PluginSource
    let target: PluginPixelTarget
    let selection: SelectionSnapshot?
    let offsets: [UUID:CGPoint]
    init(source: PluginSource,target: PluginPixelTarget,selection: SelectionSnapshot?,offsets: [UUID:CGPoint]) {
        self.source=source; self.target=target; self.selection=selection; self.offsets=offsets
    }
}

struct PreparedGPUPluginResult {
    let transaction: GPUTransactionCommand
    let preview: PluginGPUImage?
}
private struct GPUSurfaceKey: Hashable {
    let id: UUID
    let target: PluginPixelTarget
}

extension EditorSession {
    func prepareGPUPluginResult(_ result: PluginGPUResult, input: PluginGPUInput,
                                context: PluginGPUContext) async throws -> PreparedGPUPluginResult {
        try validateGPUPluginSource(input.source,target:input.target)
        guard result.source == input.source, !result.edits.isEmpty, result.edits.count <= 128,
              result.label.count <= 256, page.layers.contains(where:{ $0.id == input.source.layerID }) else {
            throw EditorMutationError.invalidOperation
        }
        let original=page
        var projected=page
        var changes: [TileKey:GPUHistoryTile] = [:]
        var removed=Set<TileKey>()
        var staged: [GPUSurfaceKey:PluginGPUImage] = [:]
        var touched: [GPUSurfaceKey:Set<PluginTileCoordinate>] = [:]
        var previewSurface: GPUSurfaceKey?
        for edit in result.edits {
            try context.checkCancellation()
            switch edit {
            case .createRasterLayer(let id,let properties,let image):
                try context.validate(image)
                guard image.format == .rgba8PremultipliedSRGB else { throw EditorMutationError.invalidOperation }
                let layer=try makePluginLayer(id:id,properties:properties,kind:.paint,page:projected)
                try insertPluginLayer(layer,properties:properties,page:&projected)
                try EditorMutationService.validateLayers(projected.layers,replacing:original)
                let selection=try await selectionForPluginLayer(layer,region:image.region,page:projected,input:input,context:context)
                let filtered=try await context.applying(image,over:nil,selection:selection)
                let surface=GPUSurfaceKey(id:id,target:.content)
                staged[surface]=filtered; previewSurface=previewSurface ?? surface
                touched[surface]=Set(filtered.allocatedTiles)
                for (coordinate,view) in filtered.readOnlyTiles {
                    let key=TileKey(layerID:id,x:coordinate.x,y:coordinate.y)
                    let bounds=filtered.occupiedBounds[coordinate] ?? coordinate.region
                    changes[key]=GPUHistoryTile.captured(texture:view.texture,target:.content,bounds:bounds.cgRect)
                }
            case .createFolder(let id,let properties):
                let layer=try makePluginLayer(id:id,properties:properties,kind:.folder,page:projected)
                try insertPluginLayer(layer,properties:properties,page:&projected)
                try EditorMutationService.validateLayers(projected.layers,replacing:original)
            case .writePixels(let id,let target,let image,let blend):
                try context.validate(image)
                let editTarget: LayerEditTarget=target == .mask ? .mask:.content
                try EditorMutationService.validateTarget(id,target:editTarget,page:projected)
                guard image.format == (target == .mask ? .coverage8:.rgba8PremultipliedSRGB),
                      target != .mask || blend == .replace else { throw EditorMutationError.invalidOperation }
                let region=try image.region.tileAligned()
                var base: PluginGPUImage
                let surface=GPUSurfaceKey(id:id,target:target)
                if !original.layers.contains(where:{$0.id == id}) {
                    base=try await context.makeOutput(region:region,format:image.format,defaultValue:target == .mask ? 1:0).finish()
                } else { base=try await context.requestImage(.layer(id:id,target:target,region:region)) }
                let coordinates=Set(try region.tileCoordinates(maximumCount:context.limits.maximumBytes/(256*256*image.format.bytesPerPixel)))
                if let previous=staged[surface] {
                    base=try context.overlayTiles(previous,coordinates:coordinates.intersection(touched[surface] ?? []),on:base)
                }
                let selection=try await selectionForPluginLayer(projected.layers.first {$0.id == id}!,region:image.region,page:projected,input:input,context:context)
                let merged=try await context.applying(image,over:base,selection:selection,blend:blend)
                staged[surface]=try context.overlay(merged,on:staged[surface] ?? base)
                touched[surface,default:[]].formUnion(coordinates)
                previewSurface=previewSurface ?? surface
                let finalTiles=merged.readOnlyTiles
                for coordinate in try region.tileCoordinates(maximumCount:context.limits.maximumBytes/(256*256*image.format.bytesPerPixel)) {
                    let key=TileKey(layerID:id,x:coordinate.x,y:coordinate.y,target:editTarget)
                    if let view=finalTiles[coordinate] {
                        let bounds=merged.occupiedBounds[coordinate] ?? coordinate.region
                        changes[key]=GPUHistoryTile.captured(texture:view.texture,target:editTarget,bounds:bounds.cgRect)
                        removed.remove(key)
                    } else { changes.removeValue(forKey:key); removed.insert(key) }
                }
            case .layer(let operation):
                switch operation {
                case .renameLayer(let id,let name):
                    guard let i=projected.layers.firstIndex(where:{$0.id == id}), !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                          name.count <= 256 else { throw EditorMutationError.invalidOperation }
                    projected.layers[i].name=name.trimmingCharacters(in:.whitespacesAndNewlines)
                case .setLayerOpacity(let id,let opacity):
                    guard let i=projected.layers.firstIndex(where:{$0.id == id}), opacity.isFinite, (0...1).contains(opacity) else { throw EditorMutationError.invalidOperation }
                    projected.layers[i].opacity=opacity
                case .setLayerVisibility(let id,let visible):
                    guard let i=projected.layers.firstIndex(where:{$0.id == id}) else { throw EditorMutationError.invalidOperation }
                    projected.layers[i].isVisible=visible
                case .removeLayer(let id):
                    let ids=Set(projected.layers.filter { $0.id == id || projected.isDescendant($0.id,of:id) }.map(\.id))
                    guard !ids.isEmpty, ids.allSatisfy({!projected.isEffectivelyLocked($0)}) else { throw EditorMutationError.locked }
                    projected.layers.removeAll { ids.contains($0.id) }
                case .createRasterLayer: throw EditorMutationError.invalidOperation
                }
                try EditorMutationService.validateLayers(projected.layers,replacing:original)
            }
        }
        try await context.waitForGPU()
        try validateGPUPluginSource(input.source,target:input.target)
        let retained=Set(projected.layers.map(\.id))
        changes=changes.filter { retained.contains($0.key.layerID) }
        removed.formUnion(renderer.tileKeys.filter {!retained.contains($0.layerID)})
        let keys=Set(changes.keys).union(removed)
        let patches=keys.map { GPUTexturePatch(key:$0,before:nil,after:changes[$0]) }
        let transaction=GPUTransactionCommand(label:result.label,beforeLayers:original.layers,afterLayers:projected.layers,patches:patches)
        try EditorMutationService.validate(.gpuTransaction(transaction),page:original)
        let preview=previewSurface.flatMap { retained.contains($0.id) ? staged[$0]:nil }
        return PreparedGPUPluginResult(transaction:transaction,preview:preview)
    }
    private func makePluginLayer(id: UUID,properties: PluginNewLayerProperties,kind: LayerRecord.Kind,page: PageRecord) throws -> LayerRecord {
        guard !page.layers.contains(where:{$0.id == id}), properties.name.count <= 256,
              !properties.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              properties.opacity.isFinite, (0...1).contains(properties.opacity), (-99...99).contains(properties.z) else { throw EditorMutationError.invalidOperation }
        return LayerRecord(id:id,name:properties.name,kind:kind,parentID:properties.parentID,opacity:properties.opacity,
            z:properties.z,isParallaxEnabled:properties.isParallaxEnabled,blendMode:LayerBlendMode(rawValue:properties.blendMode.rawValue)!,hasMask:properties.hasMask)
    }
    private func insertPluginLayer(_ layer: LayerRecord,properties: PluginNewLayerProperties,page: inout PageRecord) throws {
        if let parent=layer.parentID {
            guard page.layers.contains(where:{$0.id == parent && $0.kind == .folder}) else { throw EditorMutationError.invalidOperation }
            guard !page.isEffectivelyLocked(parent) else { throw EditorMutationError.locked }
        }
        let index: Int
        if let above=properties.aboveLayerID {
            guard let target=page.layers.first(where:{$0.id == above}), target.parentID == layer.parentID,
                  let range=page.subtreeRange(of:above) else { throw EditorMutationError.invalidOperation }
            index=range.upperBound
        } else if let parent=layer.parentID { index=page.subtreeRange(of:parent)!.upperBound }
        else { index=page.layers.count }
        page.layers.insert(layer,at:index)
    }
    private func selectionForPluginLayer(_ layer: LayerRecord,region: PluginRegion,page: PageRecord,
                                         input: PluginGPUInput,context: PluginGPUContext) async throws -> PluginGPUImage? {
        guard input.hasSelection else { return nil }
        var z=0, current: UUID?=layer.id, seen=Set<UUID>()
        while let id=current, seen.insert(id).inserted, let value=page.layers.first(where:{$0.id == id}) {
            if value.isParallaxEnabled { z += value.z }
            current=value.parentID
        }
        let offset=PluginPoint(x:input.parallaxUnitOffset.x*Double(z),y:input.parallaxUnitOffset.y*Double(z))
        return try await context.requestImage(.selectionTranslated(offset:offset,region:region))
    }

}

extension PluginRegion {
    var cgRect: CGRect { CGRect(x:x,y:y,width:width,height:height) }
    func tileAligned() throws -> PluginRegion {
        let x0=Int(floor(Double(x)/256))*256, y0=Int(floor(Double(y)/256))*256
        let x1=(Int(floor(Double(maxX-1)/256))+1)*256, y1=(Int(floor(Double(maxY-1)/256))+1)*256
        return try PluginRegion(x:x0,y:y0,width:x1-x0,height:y1-y0)
    }
}
