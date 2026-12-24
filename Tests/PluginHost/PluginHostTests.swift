import XCTest
import Foundation
import MangarPluginSDK
import GrayscalePlugin
import GrayscalePluginUI
@_spi(Host) import MangarPluginUI
import SwiftUI
import UIKit
import Metal
import Security
@testable import Mangar

@MainActor
final class PluginHostTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at:root) }
        roots = []
        super.tearDown()
    }

    private func session(negative: Bool = false) throws -> EditorSession {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mangar")
        roots.append(root)
        let page = PageRecord.blank(width:32,height:32,boundary:negative ? .unlimited : CanvasBoundary(width:32,height:32))
        let source = page.layers.last!.id
        var data = Data(count:256*256*4)
        let px = negative ? 255 : 0
        data[px*4] = 255; data[px*4+3] = 255
        let key = TileKey(layerID:source,x:negative ? -1 : 0,y:0)
        let manifest = ProjectManifest(pageIDs:[page.id],selectedPageID:page.id,purpose:negative ? .unrestricted : .book)
        try ProjectStore(root:root).save(manifest:manifest,page:page,changedTiles:[key:data],allTileKeys:[key],
                                         thumbnail:nil,tileBounds:[key:CGRect(x:negative ? -1 : 0,y:0,width:1,height:1)])
        return try EditorSession(projectURL:root)
    }

    private func run(_ session: EditorSession) async throws -> (PluginResult,[PreparedPluginEdit]) {
        let (input,coverage) = try session.preparePluginInput()
        return try await Task.detached {
            let result = try await GrayscalePlugin().process(input) { _ in }
            return (result,try PluginPixelPreparation.prepare(result,input:input,coverage:coverage))
        }.value
    }

    private func inspectGPUImage(_ image: PluginGPUImage) async throws -> PluginCPUBuffer {
        let device=try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let context=try PluginGPUContext(device:device)
        return try await context.exportCPU(context.shareInput(image),region:image.region)
    }

    private func waitForPreview(_ controller: NativePluginController) async throws {
        for _ in 0..<500 {
            if controller.canAccept || controller.error != nil { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTAssertNil(controller.error)
        XCTAssertTrue(controller.canAccept,"Preview should become acceptable without a manual run")
    }

    private func waitForCommit(_ controller: NativePluginController) async throws {
        for _ in 0..<1000 {
            if !controller.isRunning { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTAssertFalse(controller.isRunning)
        XCTAssertNil(controller.error)
    }

    func testDisjointPluginRegionsProjectTheSameOffsetIndependently() async throws {
        let projector = try LayerSelectionProjection(device: XCTUnwrap(MTLCreateSystemDefaultDevice()))
        let first = SelectionTileKey(x: 0, y: 0), second = SelectionTileKey(x: 3, y: 0)
        let snapshot = SelectionSnapshot(defaultCoverage: 0, tiles: [:], tileBounds: [:], bounds: .null,
                                         outlineKeys: [], fullKeys: [first, second])
        let offset = CGPoint(x: 8, y: 0)
        let initial = try XCTUnwrap(projector.project(snapshot, offset: offset, only: [first]))
        XCTAssertNotNil(initial.tiles[first])
        XCTAssertNil(initial.tiles[second])
        let next = try XCTUnwrap(projector.project(snapshot, offset: offset, only: [second]))
        XCTAssertNotNil(next.tiles[second])
        let full = try XCTUnwrap(projector.project(snapshot, offset: offset))
        XCTAssertNotNil(full.tiles[first])
        XCTAssertNotNil(full.tiles[second])
    }

    func testSmallGPUCropFindsSignedTilesAndClampsOutsideTheImage() async throws {
        let context = try PluginGPUContext(device: XCTUnwrap(MTLCreateSystemDefaultDevice()))
        let region = try PluginRegion(x: -257, y: -1, width: 514, height: 1)
        var rgba = Array(repeating: UInt8(255), count: region.width * 4)
        rgba[0] = 17
        rgba[4] = 42
        let image = try await context.uploadCPU(PluginCPUBuffer(region: region, format: .rgba8PremultipliedSRGB,
                                                               bytes: Data(rgba)))
        let acrossBoundary = try PluginRegion(x: -257, y: -1, width: 2, height: 1)
        let crop = try await context.exportCPU(image, region: acrossBoundary)
        XCTAssertEqual(Array(crop.bytes), [17, 255, 255, 255, 42, 255, 255, 255])
        let outside = try PluginRegion(x: -500, y: -8, width: 1, height: 1)
        let transparent = try await context.exportCPU(image, region: outside)
        XCTAssertEqual(Array(transparent.bytes), [0, 0, 0, 0])
        let clamped = try await context.exportCPU(image, region: outside, edge: .clamp)
        XCTAssertEqual(Array(clamped.bytes), [17, 255, 255, 255])
    }

    func testLayerBoundsAndCPUResizeUseGenericPluginTransaction() async throws {
        let session = try session(negative:true)
        let (input, context) = try session.prepareGPUPluginInvocation()
        XCTAssertNil(input.pageBounds)
        let extent = try await context.layerBounds(id:input.source.layerID)
        let region = try XCTUnwrap(extent)
        XCTAssertEqual(region, try PluginRegion(x:-1,y:0,width:1,height:1))
        XCTAssertEqual(context.counters.storageUploadBytes,0,"Reading bounds must not hydrate archived input pixels")
        XCTAssertEqual(context.counters.pixelReadbackBytes,0)

        let source = try await context.requestImage(.layer(id:input.source.layerID,target:.content,region:region))
        let pixels = try await context.exportCPU(source)
        XCTAssertEqual(pixels.bytes,Data([255,0,0,255]))
        let resizedRegion = try PluginRegion(x:region.x,y:region.y,width:2,height:1)
        var doubled = pixels.bytes
        doubled.append(pixels.bytes)
        let resized = try await context.uploadCPU(PluginCPUBuffer(region:resizedRegion,format:pixels.format,bytes:doubled))
        let id = UUID()
        let result = PluginGPUResult(source:input.source,label:"Resize",edits:[
            .createRasterLayer(id:id,properties:PluginNewLayerProperties(name:"Resize"),image:resized)
        ])
        let prepared = try await session.prepareGPUPluginResult(result,input:input,context:context)
        let preview = try XCTUnwrap(prepared.preview)
        XCTAssertEqual(preview.region,resizedRegion)
        XCTAssertTrue(try session.commitGPUPluginResult(prepared,input:input))
        XCTAssertTrue(session.page.layers.contains { $0.id == id })
        session.undo()
        XCTAssertFalse(session.page.layers.contains { $0.id == id })

        let bounded = try self.session()
        bounded.addLayer()
        let (blank, blankContext) = try bounded.prepareGPUPluginInvocation()
        XCTAssertEqual(blank.pageBounds,try PluginRegion(x:0,y:0,width:32,height:32))
        let emptyExtent = try await blankContext.layerBounds(id:blank.source.layerID)
        XCTAssertNil(emptyExtent)
    }

    func testGPUCommitPromotesTexturesAndArchivedHistoryRestoresExactPixels() async throws {
        let session=try session()
        let original=session.page, originalPixels=session.renderer.snapshot()
        let (input,context)=try session.prepareGPUPluginInvocation()
        let result=try await GrayscalePlugin().process(input,context:context) { _ in }
        let prepared=try await session.prepareGPUPluginResult(result,input:input,context:context)
        let patch=try XCTUnwrap(prepared.transaction.patches.first)
        let output=try XCTUnwrap(patch.after?.resident)
        XCTAssertFalse(session.canUndo)
        XCTAssertTrue(try session.commitGPUPluginResult(prepared,input:input))
        let version=try XCTUnwrap(session.renderer.gpuVersion(for:patch.key))
        XCTAssertTrue(version.resident === output,"Publish the sealed output texture without copying pixels")
        XCTAssertEqual(context.counters.pixelReadbackBytes,0)
        XCTAssertEqual(context.counters.pixelUploadBytes,0)
        let committed=session.page, pixels=session.renderer.snapshot()
        await GPUHistoryArchiver.shared.enqueue([version])
        await GPUHistoryArchiver.shared.flush()
        XCTAssertNotNil(version.archiveReference)
        XCTAssertNil(version.resident,"Historical backing must release its GPU pin")
        XCTAssertTrue(session.saveNow())
        XCTAssertTrue(session.renderer.dirtyTileKeys.isEmpty)
        session.undo()
        XCTAssertEqual(session.page,original)
        XCTAssertEqual(session.renderer.snapshot(),originalPixels)
        XCTAssertEqual(session.renderer.dirtyTileKeys,[patch.key])
        session.redo()
        XCTAssertEqual(session.page,committed)
        XCTAssertEqual(session.renderer.snapshot(),pixels)
        XCTAssertEqual(session.renderer.dirtyTileKeys,[patch.key])
        XCTAssertTrue(session.saveNow())
        let reopened=try EditorSession(projectURL:roots.last!)
        XCTAssertEqual(reopened.page,committed)
        XCTAssertEqual(reopened.renderer.snapshot(),pixels)
    }

    func testGPUSequentialROIAndMetadataAreOneAtomicUndo() async throws {
        let session=try session()
        let original=session.page, pixels=session.renderer.snapshot()
        let (input,context)=try session.prepareGPUPluginInvocation()
        func patch(_ x: Int,_ rgba: [UInt8]) async throws -> PluginGPUImage {
            try await context.uploadCPU(PluginCPUBuffer(region:PluginRegion(x:x,y:0,width:1,height:1),
                format:.rgba8PremultipliedSRGB,bytes:Data(rgba)))
        }
        let green=try await patch(1,[0,255,0,255]), blue=try await patch(2,[0,0,255,255])
        let result=PluginGPUResult(source:input.source,label:"ROI batch",edits:[
            .writePixels(layerID:input.source.layerID,target:.content,image:green,blend:.replace),
            .writePixels(layerID:input.source.layerID,target:.content,image:blue,blend:.replace),
            .layer(.renameLayer(id:input.source.layerID,name:"ROI result"))
        ])
        let prepared=try await session.prepareGPUPluginResult(result,input:input,context:context)
        XCTAssertEqual(prepared.transaction.patches.count,1)
        XCTAssertTrue(try session.commitGPUPluginResult(prepared,input:input))
        let key=TileKey(layerID:input.source.layerID,x:0,y:0)
        let output=try XCTUnwrap(session.renderer.snapshot()[key])
        XCTAssertEqual(Array(output.prefix(12)),[255,0,0,255,0,255,0,255,0,0,255,255])
        XCTAssertEqual(output.dropFirst(12),pixels[key]!.dropFirst(12))
        session.undo()
        XCTAssertEqual(session.page,original)
        XCTAssertEqual(session.renderer.snapshot(),pixels)
        XCTAssertFalse(session.canUndo)
        session.redo()
        XCTAssertEqual(session.renderer.snapshot()[key],output)
    }

    func testGPUDisjointROIReadsOriginalPixelsForEachNewTile() async throws {
        let session=try session()
        let sourceID=session.selectedLayerID!
        var second=Data(count:256*256*4)
        second[0]=255; second[3]=255
        let farKey=TileKey(layerID:sourceID,x:2,y:0)
        var fixture=session.renderer.snapshot(); fixture[farKey]=second
        session.renderer.restore(fixture)
        let original=session.renderer.snapshot()
        let (input,context)=try session.prepareGPUPluginInvocation()
        func patch(_ x: Int,_ rgba: [UInt8]) async throws -> PluginGPUImage {
            try await context.uploadCPU(PluginCPUBuffer(region:PluginRegion(x:x,y:0,width:1,height:1),format:.rgba8PremultipliedSRGB,bytes:Data(rgba)))
        }
        let first=try await patch(1,[0,255,0,255]), far=try await patch(513,[0,0,255,255])
        let result=PluginGPUResult(source:input.source,label:"Disjoint",edits:[
            .writePixels(layerID:sourceID,target:.content,image:first,blend:.replace),
            .writePixels(layerID:sourceID,target:.content,image:far,blend:.replace)
        ])
        let prepared=try await session.prepareGPUPluginResult(result,input:input,context:context)
        XCTAssertTrue(try session.commitGPUPluginResult(prepared,input:input))
        let pixels=try XCTUnwrap(session.renderer.snapshot()[farKey])
        XCTAssertEqual(Array(pixels.prefix(8)),[255,0,0,255,0,0,255,255])
        session.undo()
        XCTAssertEqual(session.renderer.snapshot(),original)
    }

    func testGPUFolderMaskAndPlacementUseGenericBatch() async throws {
        let session=try session()
        let original=session.page
        let (input,context)=try session.prepareGPUPluginInvocation()
        let source=try await context.requestImage(.layer(id:input.source.layerID,target:.content,region:nil))
        let folder=UUID(), layer=UUID()
        let mask=try await context.uploadCPU(PluginCPUBuffer(region:PluginRegion(x:0,y:0,width:1,height:1),format:.coverage8,bytes:Data([127])))
        let result=PluginGPUResult(source:input.source,label:"Grouped outputs",edits:[
            .createFolder(id:folder,properties:PluginNewLayerProperties(name:"AI group")),
            .createRasterLayer(id:layer,properties:PluginNewLayerProperties(name:"Color",parentID:folder,opacity:0.5,blendMode:.multiply,hasMask:true),image:source),
            .writePixels(layerID:layer,target:.mask,image:mask,blend:.replace)
        ])
        let prepared=try await session.prepareGPUPluginResult(result,input:input,context:context)
        XCTAssertTrue(try session.commitGPUPluginResult(prepared,input:input))
        let record=try XCTUnwrap(session.page.layers.first {$0.id == layer})
        XCTAssertEqual(record.parentID,folder)
        XCTAssertEqual(record.opacity,0.5)
        XCTAssertEqual(record.blendMode,.multiply)
        let bytes=try XCTUnwrap(session.renderer.snapshot()[TileKey(layerID:layer,x:0,y:0,target:.mask)])
        XCTAssertEqual(bytes.first,127)
        XCTAssertTrue(bytes.dropFirst().allSatisfy {$0 == 255})
        session.undo()
        XCTAssertEqual(session.page,original)
        session.redo()
        XCTAssertEqual(session.page.layers.count,original.layers.count+2)
    }

    func testGPUCompositeAndStaleResultValidation() async throws {
        let session=try session()
        let (input,context)=try session.prepareGPUPluginInvocation()
        let composite=try await context.requestImage(.composite(region:PluginRegion(x:0,y:0,width:2,height:1)))
        let pixels=try await inspectGPUImage(composite)
        XCTAssertEqual(Array(pixels.bytes.prefix(4)),[255,0,0,255])
        XCTAssertEqual(context.counters.pixelReadbackBytes,0)
        let result=PluginGPUResult(source:input.source,label:"Stale",edits:[.layer(.renameLayer(id:input.source.layerID,name:"Stale"))])
        let prepared=try await session.prepareGPUPluginResult(result,input:input,context:context)
        session.renameLayer(input.source.layerID,to:"Current")
        let current=session.page
        XCTAssertThrowsError(try session.commitGPUPluginResult(prepared,input:input))
        XCTAssertEqual(session.page,current)
    }

    func testGPUHistoryCompactsAtExistingLimitAndPreservesRedo() async throws {
        let session=try session()
        for n in 0..<50 {
            let (input,context)=try session.prepareGPUPluginInvocation()
            let result=PluginGPUResult(source:input.source,label:"Rename",edits:[.layer(.renameLayer(id:input.source.layerID,name:"GPU \(n)"))])
            let prepared=try await session.prepareGPUPluginResult(result,input:input,context:context)
            XCTAssertTrue(try session.commitGPUPluginResult(prepared,input:input))
        }
        for _ in 0..<48 { session.undo() }
        XCTAssertFalse(session.canUndo)
        XCTAssertEqual(session.page.layers.last?.name,"GPU 1")
        for _ in 0..<48 { session.redo() }
        XCTAssertFalse(session.canRedo)
        XCTAssertEqual(session.page.layers.last?.name,"GPU 49")
    }

    func testGPUInvalidBackingRejectsBeforePublication() async throws {
        let session=try session()
        let page=session.page, pixels=session.renderer.snapshot()
        let key=TileKey(layerID:page.layers.last!.id,x:0,y:0)
        let bad=GPUHistoryTile(encoded:Data([1,2,3]),target:.content,bounds:CGRect(x:0,y:0,width:1,height:1))
        let transaction=GPUTransactionCommand(label:"Broken",beforeLayers:page.layers,afterLayers:page.layers,
            patches:[GPUTexturePatch(key:key,before:nil,after:bad)])
        XCTAssertThrowsError(try session.renderer.validateGPUTransaction(transaction,forward:true))
        XCTAssertEqual(session.page,page)
        XCTAssertEqual(session.renderer.snapshot(),pixels)
        XCTAssertFalse(session.canUndo)
    }

    func testOpeningPanelReadsUnsavedStrokeAndAutomaticallyGeneratesPreview() async throws {
        let session = try session()
        session.beginStroke(at:CGPoint(x:16,y:16),pressure:1,timestamp:0,altitude:.pi/2,azimuth:0)
        session.endStroke()
        XCTAssertTrue(session.needsSave)
        let (expected,_) = try session.preparePluginInput()
        XCTAssertGreaterThan(expected.image.width,1)
        let controller = session.plugins
        controller.present()
        try await waitForPreview(controller)
        let image=try XCTUnwrap(controller.inputGPUPreview)
        XCTAssertEqual(image.region.width,expected.image.width)
        XCTAssertEqual(image.region.height,expected.image.height)
        let pixels=try await inspectGPUImage(image)
        XCTAssertEqual(Array(pixels.bytes),expected.image.rgba)
        XCTAssertNotNil(controller.outputGPUPreview)
        XCTAssertNil(controller.inputPreview)
        XCTAssertNil(controller.outputPreview)
        XCTAssertEqual(controller.gpuCounters.pixelReadbackBytes,0)
        XCTAssertEqual(controller.gpuCounters.pixelUploadBytes,0)
        let layerCount = session.page.layers.count
        controller.accept()
        try await waitForCommit(controller)
        XCTAssertEqual(session.page.layers.count,layerCount+1)
        session.undo()
        XCTAssertEqual(session.page.layers.count,layerCount)
    }

    func testParameterChangesPreserveInputAndAutomaticallyRefreshLatestResult() async throws {
        let session = try session()
        let controller = session.plugins
        controller.present()
        try await waitForPreview(controller)
        let input = try XCTUnwrap(controller.inputGPUPreview)
        controller.configurationBinding(for:controller.selectedID,defaults:PluginConfiguration(GrayscalePluginSettings())).wrappedValue = PluginConfiguration(GrayscalePluginSettings(strength:0.2))
        XCTAssertFalse(controller.canAccept)
        XCTAssertTrue(controller.inputGPUPreview === input)
        controller.configurationBinding(for:controller.selectedID,defaults:PluginConfiguration(GrayscalePluginSettings())).wrappedValue = PluginConfiguration(GrayscalePluginSettings(strength:0))
        try await waitForPreview(controller)
        let result=try await inspectGPUImage(XCTUnwrap(controller.outputGPUPreview))
        let original=try await inspectGPUImage(input)
        XCTAssertEqual(result.bytes,original.bytes,"Latest strength 0 must replace the previous grayscale result")
        XCTAssertEqual(controller.gpuCounters.pixelReadbackBytes,0)
        XCTAssertFalse(session.canUndo)
        controller.close()
    }

    func testClosingPanelCancelsScheduledParameterPreview() async throws {
        let session = try session()
        let controller = session.plugins
        controller.present()
        try await waitForPreview(controller)
        controller.configurationBinding(for:controller.selectedID,defaults:PluginConfiguration(GrayscalePluginSettings())).wrappedValue = PluginConfiguration(GrayscalePluginSettings(strength:0.5))
        controller.close()
        try await Task.sleep(for:.milliseconds(350))
        XCTAssertFalse(controller.isRunning)
        XCTAssertFalse(controller.canAccept)
        XCTAssertNil(controller.inputPreview)
        XCTAssertNil(controller.outputPreview)
        XCTAssertFalse(session.canUndo)
    }

    func testDocumentEditInvalidatesCachedPluginInput() async throws {
        let session = try session()
        let controller = session.plugins
        controller.present()
        try await waitForPreview(controller)
        XCTAssertFalse(controller.timings.inputWasCached)
        session.beginStroke(at:CGPoint(x:16,y:16),pressure:1,timestamp:0,altitude:.pi/2,azimuth:0)
        session.endStroke()
        controller.configurationBinding(for:controller.selectedID,defaults:PluginConfiguration(GrayscalePluginSettings())).wrappedValue = PluginConfiguration(GrayscalePluginSettings(strength:0.5))
        try await waitForPreview(controller)
        XCTAssertFalse(controller.timings.inputWasCached)
        XCTAssertGreaterThan(try XCTUnwrap(controller.inputGPUPreview).region.width,1)
        controller.close()
    }

    func testPluginCommitUndoRedoAndSaveWithoutReexecutingPlugin() async throws {
        let session = try session()
        let original = session.page
        let originalPixels = session.renderer.snapshot()
        let (result,prepared) = try await run(session)
        XCTAssertTrue(try session.commitPluginResult(result,prepared:prepared))
        XCTAssertEqual(session.page.layers.count,original.layers.count+1)
        let committed = session.page
        let pixels = session.renderer.snapshot()
        let layer = try XCTUnwrap(committed.layers.first { !original.layers.map(\.id).contains($0.id) })
        let output = try XCTUnwrap(pixels[TileKey(layerID:layer.id,x:0,y:0)])
        XCTAssertEqual(Array(output.prefix(4)),[54,54,54,255])
        session.plugins.close()
        session.undo()
        XCTAssertEqual(session.page,original)
        XCTAssertEqual(session.renderer.snapshot(),originalPixels)
        session.redo()
        XCTAssertEqual(session.page,committed)
        XCTAssertEqual(session.renderer.snapshot(),pixels)
        XCTAssertTrue(session.saveNow())
        let reopened = try EditorSession(projectURL:roots.last!)
        XCTAssertEqual(reopened.page,committed)
        XCTAssertEqual(reopened.renderer.snapshot(),pixels)
        XCTAssertFalse(reopened.canUndo)
    }

    func testBatchMetadataAndImageHaveOneUndoStep() async throws {
        let session = try session()
        let original = session.page
        let (input,_) = try session.preparePluginInput()
        let gray = try await GrayscalePlugin().process(input) { _ in }
        let result = PluginResult(source:input.source,label:"Batch",edits:gray.edits + [
            .renameLayer(id:input.source.layerID,name:"Renamed"),
            .setLayerOpacity(id:input.source.layerID,opacity:0.5)
        ])
        let prepared = try PluginPixelPreparation.prepare(result,input:input,coverage:nil)
        XCTAssertTrue(try session.commitPluginResult(result,prepared:prepared))
        XCTAssertEqual(session.page.layers.last(where: { $0.id == input.source.layerID })?.name,"Renamed")
        session.undo()
        XCTAssertEqual(session.page,original)
        XCTAssertFalse(session.canUndo)
        XCTAssertTrue(session.canRedo)
    }

    func testCorruptLaterPatchRollsBackAndPreservesRedo() async throws {
        let session = try session()
        let (result,prepared) = try await run(session)
        XCTAssertTrue(try session.commitPluginResult(result,prepared:prepared))
        session.undo()
        let before = session.page, pixels = session.renderer.snapshot(), revision = session.historyRevision
        let (input,_) = try session.preparePluginInput()
        let proposal = PluginResult(source:input.source,label:"Broken",edits:result.edits)
        let bad: [PreparedPluginEdit] = [.image(name:"Partial",tiles:[
            PreparedPluginTile(x:0,y:0,encodedPixels:try TileCodec.encode(Data(repeating:255,count:256*256*4))),
            PreparedPluginTile(x:1,y:0,encodedPixels:Data([1,2,3]))
        ])]
        XCTAssertFalse(try session.commitPluginResult(proposal,prepared:bad))
        XCTAssertEqual(session.page,before)
        XCTAssertEqual(session.renderer.snapshot(),pixels)
        XCTAssertEqual(session.historyRevision,revision)
        XCTAssertTrue(session.canRedo)
        session.redo()
        XCTAssertEqual(session.page.layers.count,before.layers.count+1)
    }

    func testInvalidLaterMetadataDoesNotApplyEarlierEdit() async throws {
        let session = try session()
        let before = session.page
        let (input,_) = try session.preparePluginInput()
        let result = PluginResult(source:input.source,label:"Invalid",edits:[
            .renameLayer(id:input.source.layerID,name:"Must not apply"),
            .setLayerOpacity(id:input.source.layerID,opacity:.nan)
        ])
        let prepared = try PluginPixelPreparation.prepare(result,input:input,coverage:nil)
        XCTAssertThrowsError(try session.commitPluginResult(result,prepared:prepared))
        XCTAssertEqual(session.page,before)
        XCTAssertFalse(session.canUndo)
    }

    func testSelectionChangeInvalidatesResultAndCoverageLimitsOutput() async throws {
        let session = try session()
        let (stale,prepared) = try await run(session)
        session.changeSelection(.clear)
        XCTAssertThrowsError(try session.commitPluginResult(stale,prepared:prepared))
        let (input,_) = try session.preparePluginInput()
        let result = try await GrayscalePlugin().process(input) { _ in }
        let limited = try PluginPixelPreparation.prepare(result,input:input,coverage:[128])
        XCTAssertTrue(try session.commitPluginResult(result,prepared:limited))
        let id = session.page.layers.last!.id
        let data = try XCTUnwrap(session.renderer.snapshot()[TileKey(layerID:id,x:0,y:0)])
        XCTAssertEqual(Array(data.prefix(4)),[27,27,27,128])
    }

    func testNegativeOriginAndPremultipliedImageValidation() async throws {
        let session = try session(negative:true)
        let (result,prepared) = try await run(session)
        XCTAssertTrue(try session.commitPluginResult(result,prepared:prepared))
        let id = session.page.layers.last!.id
        let data = try XCTUnwrap(session.renderer.snapshot()[TileKey(layerID:id,x:-1,y:0)])
        XCTAssertEqual(Array(data[255*4..<256*4]),[54,54,54,255])
        let (input,_) = try session.preparePluginInput()
        let bad = PluginResult(source:input.source,label:"Invalid alpha",edits:[
            .createRasterLayer(name:"Bad",image:try PluginImage(width:1,height:1,rgba:[255,0,0,0]),originX:0,originY:0)
        ])
        XCTAssertThrowsError(try PluginPixelPreparation.prepare(bad,input:input,coverage:nil))
    }

    func testSharedValidationRejectsLockedAncestorAndMalformedTree() async throws {
        let folder = LayerRecord(name:"Locked",kind:.folder,isLocked:true)
        let child = LayerRecord(name:"Child",parentID:folder.id)
        var page = PageRecord.blank()
        page.layers = [folder,child]
        XCTAssertThrowsError(try EditorMutationService.validateTarget(child.id,target:.content,page:page))
        XCTAssertThrowsError(try EditorMutationService.validate(.replaceLayerStack([folder]),page:page))
        var orphan = child; orphan.parentID = UUID()
        XCTAssertThrowsError(try EditorMutationService.validateLayers([orphan],replacing:page))
        var invalid = child; invalid.opacity = .infinity
        XCTAssertThrowsError(try EditorMutationService.validateLayers([folder,invalid],replacing:page))
    }

    func testHistoryCompactionRetains48Transactions() async throws {
        let session = try session()
        for i in 0..<50 {
            let (input,_) = try session.preparePluginInput()
            let result = PluginResult(source:input.source,label:"Rename",edits:[.renameLayer(id:input.source.layerID,name:"Layer \(i)")])
            let prepared = try PluginPixelPreparation.prepare(result,input:input,coverage:nil)
            XCTAssertTrue(try session.commitPluginResult(result,prepared:prepared))
        }
        for _ in 0..<48 { session.undo() }
        XCTAssertFalse(session.canUndo)
        XCTAssertEqual(session.page.layers.last?.name,"Layer 1")
        for _ in 0..<48 { session.redo() }
        XCTAssertEqual(session.page.layers.last?.name,"Layer 49")
    }

    func testControllerDropsLateResultAfterCancellation() async throws {
        let session = try session()
        let gate = PluginTestGate()
        let registration = NativePluginContribution(id:"test.delayed",title:{ "Test" },defaults:false,
            settings:{ _ in AnyView(EmptyView()) },makePlugin:{ _ in DelayedPlugin(gate:gate) })
        let controller = NativePluginController(session:session,registrations:[registration])
        controller.present()
        controller.run()
        await gate.waitUntilStarted()
        controller.close()
        await gate.release()
        try await Task.sleep(for:.milliseconds(50))
        XCTAssertFalse(controller.isRunning)
        XCTAssertFalse(controller.canAccept)
        XCTAssertNil(controller.outputPreview)
        XCTAssertFalse(session.canUndo)
    }

    func testManualPluginOnlyRunsOnRequestWithLatestTypedConfiguration() async throws {
        let session = try session()
        let id = "test.manual"
        var invocations: [ManualPluginSettings] = []
        let defaults = ManualPluginSettings(prompt: "Initial", seed: 0)
        let registration = NativePluginContribution(
            id: id, title: { "Manual" }, defaults: defaults,
            settings: { _ in AnyView(EmptyView()) },
            makeGPUPlugin: { configuration in
                invocations.append(configuration)
                return ManualTestPlugin(settings: configuration)
            }
        )
        let controller = NativePluginController(session: session, registrations: [registration])
        controller.present()
        XCTAssertFalse(controller.isRunning)

        let binding = controller.configurationBinding(for: id, defaults: PluginConfiguration(defaults))
        let settings = ManualPluginSettings(prompt: "Ink wash", seed: 42)
        binding.wrappedValue = PluginConfiguration(settings)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(invocations.isEmpty)
        XCTAssertFalse(controller.canAccept)

        controller.run()
        controller.run()
        try await waitForPreview(controller)
        XCTAssertEqual(invocations, [settings])
        controller.accept()
        XCTAssertEqual(session.page.layers.last?.name, "Ink wash 42")

        controller.present()
        XCTAssertFalse(controller.isRunning)
        XCTAssertEqual(invocations, [settings])
    }

    func testAutomaticDedicatedPreviewCannotRunOrCommitGeneration() async throws {
        let session = try session()
        let id = "test.manual"
        var previewCalls: [ManualPluginSettings] = []
        var generationCalls: [ManualPluginSettings] = []
        let defaults = ManualPluginSettings(prompt: "Initial", seed: 0)
        let contribution = NativePluginContribution(
            id: id, title: { "Separated stages" }, runPolicy: .automaticPreview,
            defaults: defaults, settings: { _ in AnyView(EmptyView()) },
            makePreview: { settings in
                previewCalls.append(settings)
                return InspectSourcePreview()
            },
            makeGPUPlugin: { settings in
                generationCalls.append(settings)
                return ManualTestPlugin(settings: settings)
            }
        )
        let controller = NativePluginController(session: session, registrations: [contribution])
        controller.present()

        for _ in 0..<500 where controller.isRunning {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(controller.error)
        XCTAssertNotNil(controller.outputGPUPreview)
        XCTAssertEqual(previewCalls, [defaults])
        XCTAssertTrue(generationCalls.isEmpty)
        XCTAssertFalse(controller.canAccept)
        controller.accept()
        XCTAssertFalse(session.canUndo)

        let updated = ManualPluginSettings(prompt: "Screen tone", seed: 5)
        controller.configurationBinding(for: id, defaults: PluginConfiguration(defaults)).wrappedValue = PluginConfiguration(updated)
        for _ in 0..<500 {
            if previewCalls.count == 2, !controller.isRunning { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(previewCalls, [defaults, updated])
        XCTAssertTrue(generationCalls.isEmpty)
        XCTAssertFalse(controller.canAccept)
        controller.run()
        try await waitForPreview(controller)
        XCTAssertEqual(generationCalls, [updated])
        controller.accept()
        XCTAssertEqual(session.page.layers.last?.name, "Screen tone 5")
        session.undo()
        XCTAssertNotEqual(session.page.layers.last?.name, "Screen tone 5")
    }

    func testGPUControllerDropsLateResultAfterCancellation() async throws {
        let session=try session(), gate=PluginTestGate()
        let registration=NativePluginContribution(id:"test.gpu-delayed",title:{ "Test" },defaults:false,
            settings:{ _ in AnyView(EmptyView()) },makeGPUPlugin:{ _ in DelayedGPUPlugin(gate:gate) })
        let controller=NativePluginController(session:session,registrations:[registration])
        controller.present()
        controller.run()
        await gate.waitUntilStarted()
        controller.close()
        await gate.release()
        try await Task.sleep(for:.milliseconds(50))
        XCTAssertFalse(controller.isRunning)
        XCTAssertFalse(controller.canAccept)
        XCTAssertNil(controller.outputGPUPreview)
        XCTAssertFalse(session.canUndo)
    }

    func testGPUPreviewFailurePreventsAcceptAndReportsError() async throws {
        let session=try session()
        let controller=session.plugins
        controller.present()
        try await waitForPreview(controller)
        let image=try XCTUnwrap(controller.outputGPUPreview)
        controller.previewFailed(image,PluginGPUError.executionFailed)
        XCTAssertFalse(controller.canAccept)
        XCTAssertNotNil(controller.error)
        XCTAssertFalse(session.canUndo)
    }

    func testReopeningPageCannotReuseOldSourceToken() async throws {
        let session = try session()
        let (result,prepared) = try await run(session)
        session.addPage(at:1,isSpread:false)
        let other = session.manifest.pageIDs.last!
        let original = session.page.id
        XCTAssertTrue(session.selectPage(other))
        XCTAssertTrue(session.selectPage(original))
        XCTAssertThrowsError(try session.commitPluginResult(result,prepared:prepared))
        XCTAssertFalse(session.canUndo)
    }

    func testNativePanelPreviewAcceptAndCancel() async throws {
        let session = try session()
        let before = session.page, pixels = session.renderer.snapshot()
        let controller = session.plugins
        controller.present()
        for _ in 0..<500 {
            if !controller.isRunning { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTAssertNil(controller.error)
        XCTAssertTrue(controller.canAccept)
        XCTAssertNotNil(controller.inputGPUPreview)
        XCTAssertNotNil(controller.outputGPUPreview)
        XCTAssertEqual(session.page,before)
        XCTAssertEqual(session.renderer.snapshot(),pixels)
        let host = UIHostingController(rootView:NativePluginPanel(controller:controller).preferredColorScheme(.dark))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene:scene)
        window.frame = CGRect(x:0,y:0,width:1024,height:768)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previousWindow?.makeKeyAndVisible() }
        host.view.backgroundColor = .darkGray
        host.view.layoutIfNeeded()
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertNotNil(host.view.window)
        let screenshot = UIGraphicsImageRenderer(size:window.bounds.size).image { _ in
            window.drawHierarchy(in:window.bounds,afterScreenUpdates:true)
        }
        let attachment = XCTAttachment(image:screenshot)
        attachment.name = "Native plugin panel"
        attachment.lifetime = .keepAlways
        add(attachment)
        controller.close()
        XCTAssertEqual(session.page,before)
        XCTAssertFalse(session.canUndo)
        controller.present()
        for _ in 0..<500 {
            if !controller.isRunning { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTAssertTrue(controller.canAccept)
        controller.accept()
        try await waitForCommit(controller)
        XCTAssertFalse(controller.isPresented)
        XCTAssertEqual(session.page.layers.count,before.layers.count+1)
        session.undo()
        XCTAssertEqual(session.page,before)
    }

    func testTileWorkspaceBudgetPreventsThinImageAmplification() async throws {
        let session = try session()
        let (original,_) = try session.preparePluginInput()
        let image = try PluginImage(width:1,height:257,rgba:Array(repeating:255,count:257*4))
        let input = PluginInput(source:original.source,image:image)
        let result = try await GrayscalePlugin().process(input) { _ in }
        XCTAssertThrowsError(try PluginPixelPreparation.prepare(result,input:input,coverage:nil,tileByteBudget:256*256*4))
        XCTAssertFalse(session.canUndo)
    }

    func test4096ImagePreviewAndCommitPerformance() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mangar")
        roots.append(root)
        let size = 4096
        let page = PageRecord.blank(width:size,height:size)
        let layerID = page.layers.last!.id
        var tiles: [TileKey:Data] = [:], bounds: [TileKey:CGRect] = [:]
        for y in 0..<16 { for x in 0..<16 {
            // Incompressible RGB stresses data movement and history encoding.
            // Fixture generation is outside the timed regions.
            var tile = Data(count:256*256*4)
            let status = tile.withUnsafeMutableBytes { raw -> OSStatus in
                let status = SecRandomCopyBytes(kSecRandomDefault,raw.count,raw.baseAddress!)
                guard status == errSecSuccess else { return status }
                let pixels = raw.bindMemory(to:UInt32.self)
                for i in pixels.indices { pixels[i] |= 0xff000000 }
                return errSecSuccess
            }
            XCTAssertEqual(status,errSecSuccess)
            let key = TileKey(layerID:layerID,x:x,y:y)
            tiles[key] = tile
            bounds[key] = CGRect(x:x*256,y:y*256,width:256,height:256)
        } }
        try ProjectStore(root:root).save(manifest:ProjectManifest(pageIDs:[page.id],selectedPageID:page.id),page:page,
            changedTiles:tiles,allTileKeys:Set(tiles.keys),thumbnail:nil,tileBounds:bounds)
        let session = try EditorSession(projectURL:root)
        let controller = session.plugins
        let start = ContinuousClock.now
        controller.present()
        try await waitForPreview(controller)
        let initial = controller.timings
        print("PLUGIN_PERF initial_4096 total_ms=\(PluginRunTimings.milliseconds(since:start)) input_ms=\(initial.inputMilliseconds) gpu_ms=\(initial.processingMilliseconds) preview_ms=\(initial.previewMilliseconds)")
        XCTAssertEqual(initial.pixelCount,size*size)
        XCTAssertEqual(initial.preparationMilliseconds,0,"Preview must not prepare history tiles")
        XCTAssertEqual(controller.gpuCounters.pixelReadbackBytes,0)
        XCTAssertEqual(controller.gpuCounters.pixelUploadBytes,0)
        XCTAssertLessThan(initial.inputMilliseconds+initial.processingMilliseconds+initial.previewMilliseconds,2000)
        let warmStart = ContinuousClock.now
        controller.configurationBinding(for:controller.selectedID,defaults:PluginConfiguration(GrayscalePluginSettings())).wrappedValue = PluginConfiguration(GrayscalePluginSettings(strength:0.8))
        try await waitForPreview(controller)
        let warm = controller.timings
        print("PLUGIN_PERF cached_4096 total_including_debounce_ms=\(PluginRunTimings.milliseconds(since:warmStart)) input_ms=\(warm.inputMilliseconds) gpu_ms=\(warm.processingMilliseconds) preview_ms=\(warm.previewMilliseconds)")
        XCTAssertTrue(warm.inputWasCached)
        XCTAssertLessThan(warm.inputMilliseconds,20)
        XCTAssertLessThan(warm.processingMilliseconds+warm.previewMilliseconds,1000)
        controller.accept()
        try await waitForCommit(controller)
        let committed = controller.timings
        print("PLUGIN_PERF commit_4096 preparation_ms=\(committed.preparationMilliseconds) commit_ms=\(committed.commitMilliseconds)")
        XCTAssertLessThan(committed.preparationMilliseconds+committed.commitMilliseconds,3000)
        XCTAssertEqual(session.page.layers.count,page.layers.count+1)
        XCTAssertEqual(controller.gpuCounters.pixelReadbackBytes,0)
        XCTAssertEqual(controller.gpuCounters.pixelUploadBytes,0)
    }
}

private actor PluginTestGate {
    var started = false
    var startedWaiter: CheckedContinuation<Void,Never>?
    var resumeWorker: CheckedContinuation<Void,Never>?
    func pause() async {
        await withCheckedContinuation { continuation in
            resumeWorker = continuation; started = true
            startedWaiter?.resume(); startedWaiter = nil
        }
    }
    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { startedWaiter = $0 }
    }
    func release() { resumeWorker?.resume(); resumeWorker = nil }
}

private struct DelayedPlugin: NativeImagePlugin {
    let descriptor = PluginDescriptor(id:"test.delayed",name:"Test",version:"1")
    let gate: PluginTestGate
    func process(_ input:PluginInput,progress:@escaping PluginProgress) async throws -> PluginResult {
        await gate.pause() // Deliberately ignores cancellation, like a late HTTP response.
        return PluginResult(source:input.source,label:"Late",edits:[
            .createRasterLayer(name:"Late",image:input.image,originX:input.originX,originY:input.originY)
        ])
    }
}

private struct DelayedGPUPlugin: NativeGPUImagePlugin {
    let descriptor=PluginDescriptor(id:"test.gpu-delayed",name:"Test",version:"1",apiVersion:2)
    let gate: PluginTestGate
    func process(_ input: PluginGPUInput,context: PluginGPUContext,progress: @escaping PluginProgress) async throws -> PluginGPUResult {
        await gate.pause() // Simulates a remote response that ignores cancellation.
        return PluginGPUResult(source:input.source,label:"Late",edits:[.layer(.renameLayer(id:input.source.layerID,name:"Late"))])
    }
}


private nonisolated struct ManualPluginSettings: Equatable, Sendable {
    let prompt: String
    let seed: Int
}

private nonisolated struct ManualTestPlugin: NativeGPUImagePlugin {
    let descriptor = PluginDescriptor(id: "test.manual", name: "Manual", version: "1", apiVersion: 2)
    let settings: ManualPluginSettings

    func process(_ input: PluginGPUInput, context: PluginGPUContext,
                 progress: @escaping PluginProgress) async throws -> PluginGPUResult {
        PluginGPUResult(source: input.source, label: "Manual", edits: [
            .layer(.renameLayer(id: input.source.layerID, name: "\(settings.prompt) \(settings.seed)"))
        ])
    }
}


private nonisolated struct InspectSourcePreview: NativeGPUPreviewPlugin {
    func preview(_ input: PluginGPUInput, context: PluginGPUContext,
                 progress: @escaping PluginProgress) async throws -> PluginGPUImage {
        try await context.requestImage(.layer(id: input.source.layerID, target: .content, region: nil))
    }
}
