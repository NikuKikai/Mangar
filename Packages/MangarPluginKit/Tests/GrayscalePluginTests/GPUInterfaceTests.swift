import XCTest
import Foundation
import Metal
import MangarPluginSDK
import GrayscalePlugin

final class GPUInterfaceTests: XCTestCase {
    private func invocation(buffers: [UUID:PluginCPUBuffer],primary: UUID) throws -> (PluginGPUInput,PluginGPUContext) {
        let device=try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let context=try PluginGPUContext(device:device,provider:{ request,context in
            guard case .layer(let id,_,let region)=request, let buffer=buffers[id] else { throw PluginGPUError.unavailableInput }
            let image=try await context.uploadCPU(buffer)
            return try region.map { try context.view(image,region:$0) } ?? image
        })
        let source=PluginSource(sessionID:UUID(),projectID:UUID(),pageID:UUID(),layerID:primary,revision:0)
        let layers=buffers.keys.map { PluginLayerDescriptor(id:$0,name:"Input",parentID:nil,isRaster:true,hasMask:false,isLocked:false) }
        return (PluginGPUInput(source:source,target:.content,layers:layers),context)
    }
    private func firstImage(_ result: PluginGPUResult) throws -> PluginGPUImage {
        for edit in result.edits { if case .createRasterLayer(_,_,let image)=edit { return image } }
        throw PluginGPUError.unavailableInput
    }

    func testNativeGPUGrayscaleHasNoImplicitCPUTransfers() async throws {
        let id=UUID(), region=try PluginRegion(x:-256,y:512,width:3,height:1)
        let buffer=try PluginCPUBuffer(region:region,format:.rgba8PremultipliedSRGB,
            bytes:Data([255,0,0,255,0,128,0,128,0,0,0,0]))
        let (input,context)=try invocation(buffers:[id:buffer],primary:id)
        _ = try await context.requestImage(.layer(id:id,target:.content,region:nil))
        let uploaded=context.counters.pixelUploadBytes
        let plugin: any NativeGPUImagePlugin=try GrayscalePlugin()
        let result=try await plugin.process(input,context:context) { _ in }
        XCTAssertEqual(context.counters.pixelReadbackBytes,0)
        XCTAssertEqual(context.counters.pixelUploadBytes,uploaded)
        let image=try firstImage(result)
        let exported=try await context.exportCPU(image,region:region)
        XCTAssertEqual(Array(exported.bytes),[54,54,54,255,92,92,92,128,0,0,0,0])
        XCTAssertEqual(context.counters.pixelReadbackBytes,12)
    }

    func testIndependentNeighbourhoodPluginCrossesSignedTileBoundaries() async throws {
        let id=UUID(), region=try PluginRegion(x:-1,y:-1,width:258,height:3)
        var pixels=[UInt8](repeating:0,count:region.width*region.height*4)
        for y in 0..<region.height { for x in 0..<region.width {
            let i=(y*region.width+x)*4
            pixels[i]=x == 257 ? 255:0; pixels[i+3]=255
        } }
        let buffer=try PluginCPUBuffer(region:region,format:.rgba8PremultipliedSRGB,bytes:Data(pixels))
        let (input,context)=try invocation(buffers:[id:buffer],primary:id)
        _ = try await context.requestImage(.layer(id:id,target:.content,region:nil))
        let uploaded=context.counters.pixelUploadBytes
        let plugin: any NativeGPUImagePlugin=BoxBlurGPUPlugin()
        let result=try await plugin.process(input,context:context) { _ in }
        XCTAssertEqual(context.counters.pixelReadbackBytes,0)
        XCTAssertEqual(context.counters.pixelUploadBytes,uploaded)
        let output=try await context.exportCPU(firstImage(result),region:region)
        XCTAssertEqual(output.bytes[(1*258+255)*4],0)
        XCTAssertEqual(output.bytes[(1*258+256)*4],85)
        XCTAssertEqual(output.bytes[(1*258+257)*4],170)
    }

    func testIndependentMultiInputPlugin() async throws {
        let a=UUID(), b=UUID(), region=try PluginRegion(x:255,y:0,width:2,height:1)
        let left=try PluginCPUBuffer(region:region,format:.rgba8PremultipliedSRGB,bytes:Data([200,0,0,255,200,0,0,255]))
        let right=try PluginCPUBuffer(region:region,format:.rgba8PremultipliedSRGB,bytes:Data([0,100,0,255,0,100,0,255]))
        let (input,context)=try invocation(buffers:[a:left,b:right],primary:a)
        _ = try await context.requestImage(.layer(id:a,target:.content,region:nil))
        _ = try await context.requestImage(.layer(id:b,target:.content,region:nil))
        let uploaded=context.counters.pixelUploadBytes
        let result=try await TwoInputGPUPlugin(second:b).process(input,context:context) { _ in }
        XCTAssertEqual(context.counters.pixelReadbackBytes,0)
        XCTAssertEqual(context.counters.pixelUploadBytes,uploaded)
        let output=try await context.exportCPU(firstImage(result),region:region)
        XCTAssertEqual(Array(output.bytes),[100,50,0,255,100,50,0,255])
    }

    func testCoveragePatchPreservesOutsideRegionAndImplicitWhite() async throws {
        let context=try PluginGPUContext(device:XCTUnwrap(MTLCreateSystemDefaultDevice()))
        let region=try PluginRegion(x:0,y:0,width:256,height:256)
        let white=try await context.makeOutput(region:region,format:.coverage8,defaultValue:1).finish()
        let pixel=try PluginRegion(x:17,y:23,width:1,height:1)
        let patch=try await context.uploadCPU(PluginCPUBuffer(region:pixel,format:.coverage8,bytes:Data([0])))
        let merged=try await context.applying(patch,over:white)
        XCTAssertEqual(merged.occupiedBounds.values.first,pixel)
        XCTAssertEqual(context.counters.pixelReadbackBytes,0)
        let output=try await context.exportCPU(merged,region:region)
        XCTAssertEqual(output.bytes[23*256+17],0)
        XCTAssertEqual(output.bytes[23*256+16],255)
        XCTAssertEqual(output.bytes[24*256+17],255)
    }

    func testROIViewMaterializesWithoutLeakingOutsidePixels() async throws {
        let id=UUID(), region=try PluginRegion(x:0,y:0,width:3,height:1)
        let buffer=try PluginCPUBuffer(region:region,format:.rgba8PremultipliedSRGB,bytes:Data([255,0,0,255,0,255,0,255,0,0,255,255]))
        let (_,context)=try invocation(buffers:[id:buffer],primary:id)
        let image=try await context.requestImage(.layer(id:id,target:.content,region:nil))
        let roi=try PluginRegion(x:1,y:0,width:1,height:1)
        let clipped=try await context.materialize(context.view(image,region:roi))
        let tile=try PluginRegion(x:0,y:0,width:256,height:256)
        let output=try await context.exportCPU(clipped,region:tile)
        XCTAssertEqual(Array(output.bytes.prefix(12)),[0,0,0,0,0,255,0,255,0,0,0,0])
    }

    func testCPUExportSeparatesImplicitCoverageFromTheImageBorder() async throws {
        let context = try PluginGPUContext(device:XCTUnwrap(MTLCreateSystemDefaultDevice()))
        let region = try PluginRegion(x:-1,y:0,width:2,height:1)
        let builder = try context.makeOutput(region:region,format:.coverage8,defaultValue:1)
        let tile = try builder.tile(at:PluginTileCoordinate(x:-1,y:0))
        var black: UInt8 = 0
        tile.replace(region:MTLRegionMake2D(255,0,1,1),mipmapLevel:0,withBytes:&black,bytesPerRow:1)
        let image = try await builder.finish()
        let wholeImage = try await context.exportCPU(image)
        XCTAssertEqual(wholeImage.bytesPerRow,2)
        XCTAssertEqual(Array(wholeImage.bytes),[0,255])

        let halo = try PluginRegion(x:-2,y:0,width:4,height:1)
        let transparent = try await context.exportCPU(image,region:halo)
        let clamped = try await context.exportCPU(image,region:halo,edge:.clamp)
        XCTAssertEqual(Array(transparent.bytes),[0,0,255,0])
        XCTAssertEqual(Array(clamped.bytes),[0,0,255,255])
    }

    func testInvalidPremultiplicationIsRejectedAndEmptyOutputReleasesBudget() async throws {
        let device=try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let context=try PluginGPUContext(device:device)
        let region=try PluginRegion(x:0,y:0,width:1,height:1)
        do {
            _ = try await context.uploadCPU(PluginCPUBuffer(region:region,format:.rgba8PremultipliedSRGB,bytes:Data([255,0,0,0])))
            XCTFail("Invalid premultiplied output must never be published")
        } catch { XCTAssertEqual(error as? PluginGPUError,.invalidPixels) }
        let output=try context.makeOutput(region:region)
        let texture=try output.tile(at:PluginTileCoordinate(x:0,y:0))
        [UInt8](repeating:0,count:4).withUnsafeBytes {
            texture.replace(region:MTLRegionMake2D(0,0,1,1),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:4)
        }
        let empty=try await output.finish()
        XCTAssertTrue(empty.allocatedTiles.isEmpty)
        // Completion handlers may release retained encoding resources just after
        // their continuation resumes; allow that release to finish.
        for _ in 0..<100 where context.counters.allocatedBytes != 0 {
            try await Task.sleep(for:.milliseconds(1))
        }
        XCTAssertEqual(context.counters.allocatedBytes,0,"Sealed builders must release discarded tile leases")
    }

    func testBudgetSealingAndForeignResources() async throws {
        let device=try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let context=try PluginGPUContext(device:device,limits:PluginGPULimits(maximumBytes:256*256*4))
        let region=try PluginRegion(x:0,y:0,width:1,height:1), coordinate=try PluginTileCoordinate(x:0,y:0)
        let image=try await context.uploadCPU(PluginCPUBuffer(region:region,format:.rgba8PremultipliedSRGB,bytes:Data([1,1,1,255])))
        let output=try context.makeOutput(region:region)
        XCTAssertThrowsError(try output.tile(at:coordinate))
        let other=try PluginGPUContext(device:device)
        do { _ = try await other.readTile(image,at:coordinate); XCTFail("Foreign image must be explicitly shared") }
        catch { XCTAssertEqual(error as? PluginGPUError,.foreignResource) }
        let empty=try other.makeOutput(region:region)
        _ = try await empty.finish()
        XCTAssertThrowsError(try empty.tile(at:coordinate))
        other.cancel()
        XCTAssertThrowsError(try other.makeOutput(region:region))
        XCTAssertThrowsError(try PluginRegion(x:Int.max,y:0,width:1,height:1))
        XCTAssertThrowsError(try PluginTileCoordinate(x:Int.max,y:0))
    }
}

/// Uses only public SDK operations, deliberately independent of grayscale.
private struct BoxBlurGPUPlugin: NativeGPUImagePlugin {
    let descriptor=PluginDescriptor(id:"test.box-blur",name:"Box blur",version:"1",apiVersion:2)
    func process(_ input: PluginGPUInput,context: PluginGPUContext,progress: @escaping PluginProgress) async throws -> PluginGPUResult {
        let image=try await context.requestImage(.layer(id:input.source.layerID,target:.content,region:nil))
        let output=try context.makeOutput(region:image.region)
        let pipeline=try context.pipeline(source:"""
            #include <metal_stdlib>
            using namespace metal;
            kernel void blur(texture2d<float,access::read> src [[texture(0)]],texture2d<float,access::write> out [[texture(1)]],
                             uint2 p [[thread_position_in_grid]]) {
                float4 value=0;
                for(uint y=0;y<3;y++) for(uint x=0;x<3;x++) value+=src.read(p+uint2(x,y));
                out.write(value/9,p);
            }
            """,function:"blur")
        for coordinate in image.allocatedTiles {
            let halo=try await context.readRegion(image,region:coordinate.region.expanded(by:1),edge:.clamp)
            let target=try output.tile(at:coordinate)
            try await context.submit { command in
                guard let encoder=command.makeComputeCommandEncoder() else { throw PluginGPUError.allocationFailed }
                encoder.setComputePipelineState(pipeline)
                encoder.setTexture(halo.texture,index:0); encoder.setTexture(target,index:1)
                encoder.dispatchThreads(MTLSize(width:256,height:256,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:16,depth:1))
                encoder.endEncoding()
            }
        }
        return PluginGPUResult(source:input.source,label:"Blur",edits:[
            .createRasterLayer(id:UUID(),properties:PluginNewLayerProperties(name:"Blur"),image:try await output.finish())
        ])
    }
}

private struct TwoInputGPUPlugin: NativeGPUImagePlugin {
    let descriptor=PluginDescriptor(id:"test.two-input",name:"Mix",version:"1",apiVersion:2)
    let second: UUID
    func process(_ input: PluginGPUInput,context: PluginGPUContext,progress: @escaping PluginProgress) async throws -> PluginGPUResult {
        let a=try await context.requestImage(.layer(id:input.source.layerID,target:.content,region:nil))
        let b=try await context.requestImage(.layer(id:second,target:.content,region:nil))
        let output=try context.makeOutput(region:a.region)
        let pipeline=try context.pipeline(source:"""
            #include <metal_stdlib>
            using namespace metal;
            kernel void mixInputs(texture2d<float,access::read> a [[texture(0)]],texture2d<float,access::read> b [[texture(1)]],
                                  texture2d<float,access::write> out [[texture(2)]],uint2 p [[thread_position_in_grid]]) {
                out.write((a.read(p)+b.read(p))*0.5,p);
            }
            """,function:"mixInputs")
        for coordinate in a.allocatedTiles {
            let left=try await context.readTile(a,at:coordinate), right=try await context.readTile(b,at:coordinate)
            let target=try output.tile(at:coordinate)
            try await context.submit { command in
                guard let encoder=command.makeComputeCommandEncoder() else { throw PluginGPUError.allocationFailed }
                encoder.setComputePipelineState(pipeline)
                encoder.setTexture(left.texture,index:0); encoder.setTexture(right.texture,index:1); encoder.setTexture(target,index:2)
                encoder.dispatchThreads(MTLSize(width:256,height:256,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:16,depth:1))
                encoder.endEncoding()
            }
        }
        return PluginGPUResult(source:input.source,label:"Mix",edits:[
            .createRasterLayer(id:UUID(),properties:PluginNewLayerProperties(name:"Mix"),image:try await output.finish())
        ])
    }
}
