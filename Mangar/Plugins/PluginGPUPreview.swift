import SwiftUI
import UIKit
import MetalKit
import MangarPluginSDK

/// Display sparse GPU resources directly. No UIImage, PNG, contiguous full-page
/// buffer, texture getBytes, or plugin execution is involved in preview drawing.
struct PluginGPUPreview: UIViewRepresentable {
    let image: PluginGPUImage
    var onFailure: (PluginGPUImage,Error) -> Void
    func makeCoordinator() -> PluginGPUPreviewRenderer {
        let renderer=PluginGPUPreviewRenderer()
        renderer.onFailure=onFailure
        return renderer
    }
    func makeUIView(context: Context) -> MTKView {
        let view=MTKView(frame:.zero,device:image.readOnlyTiles.values.first?.texture.device ?? MTLCreateSystemDefaultDevice())
        view.isPaused=true; view.enableSetNeedsDisplay=true
        view.framebufferOnly=true; view.isOpaque=true
        view.colorPixelFormat = .bgra8Unorm
        view.delegate=context.coordinator
        context.coordinator.image=image
        return view
    }
    func updateUIView(_ view: MTKView,context: Context) {
        context.coordinator.onFailure=onFailure
        context.coordinator.image=image
        view.setNeedsDisplay()
    }
    static func dismantleUIView(_ view: MTKView,coordinator: PluginGPUPreviewRenderer) {
        view.delegate=nil; coordinator.image=nil
    }
}

private struct GPUPreviewQuad {
    var origin: SIMD2<Float>
    var size: SIMD2<Float>
    var viewport: SIMD2<Float>
    var uvOrigin: SIMD2<Float>
    var uvSize: SIMD2<Float>
    var mask: UInt32
    var base: Float
}

@MainActor
final class PluginGPUPreviewRenderer: NSObject, MTKViewDelegate {
    var onFailure: ((PluginGPUImage,Error) -> Void)?
    private static var pipelines: [UInt64:(MTLRenderPipelineState,MTLRenderPipelineState)] = [:]
    private var queue: MTLCommandQueue?
    private var tiles: [PluginTileCoordinate:PluginGPUReadTexture] = [:]
    var image: PluginGPUImage? {
        didSet { if oldValue !== image { tiles=image?.readOnlyTiles ?? [:] } }
    }
    func mtkView(_ view: MTKView,drawableSizeWillChange size: CGSize) { view.setNeedsDisplay() }
    func draw(in view: MTKView) {
        guard let image, let device=view.device, let pass=view.currentRenderPassDescriptor,
              let drawable=view.currentDrawable else { return }
        do {
            let (checker,pixels)=try Self.pipeline(device:device)
            if queue == nil { queue=device.makeCommandQueue() }
            guard let command=queue?.makeCommandBuffer(), let encoder=command.makeRenderCommandEncoder(descriptor:pass) else { throw PluginGPUError.allocationFailed }
            let viewport=SIMD2(Float(drawable.texture.width),Float(drawable.texture.height))
            var quad=GPUPreviewQuad(origin:.zero,size:viewport,viewport:viewport,uvOrigin:.zero,uvSize:SIMD2(1,1),mask:0,base:0)
            encoder.setRenderPipelineState(checker)
            encoder.setVertexBytes(&quad,length:MemoryLayout<GPUPreviewQuad>.stride,index:0)
            encoder.setFragmentBytes(&quad,length:MemoryLayout<GPUPreviewQuad>.stride,index:0)
            encoder.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4)
            let scale=min(Double(viewport.x)/Double(image.region.width),Double(viewport.y)/Double(image.region.height))
            let center=SIMD2((Double(viewport.x)-Double(image.region.width)*scale)/2,(Double(viewport.y)-Double(image.region.height)*scale)/2)
            if image.format == .coverage8 {
                quad=GPUPreviewQuad(origin:SIMD2(Float(center.x),Float(center.y)),size:SIMD2(Float(Double(image.region.width)*scale),Float(Double(image.region.height)*scale)),
                    viewport:viewport,uvOrigin:.zero,uvSize:SIMD2(1,1),mask:1,base:image.defaultValue)
                encoder.setVertexBytes(&quad,length:MemoryLayout<GPUPreviewQuad>.stride,index:0)
                encoder.setFragmentBytes(&quad,length:MemoryLayout<GPUPreviewQuad>.stride,index:0)
                encoder.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4)
            }
            encoder.setRenderPipelineState(pixels)
            for (coordinate,read) in tiles {
                guard let draw=coordinate.region.intersection(image.region) else { continue }
                quad=GPUPreviewQuad(origin:SIMD2(Float(Double(draw.x-image.region.x)*scale+center.x),Float(Double(draw.y-image.region.y)*scale+center.y)),
                    size:SIMD2(Float(Double(draw.width)*scale),Float(Double(draw.height)*scale)),viewport:viewport,
                    uvOrigin:SIMD2(Float(draw.x-coordinate.x*256)/256,Float(draw.y-coordinate.y*256)/256),
                    uvSize:SIMD2(Float(draw.width)/256,Float(draw.height)/256),mask:image.format == .coverage8 ? 1:0,base:image.defaultValue)
                encoder.setVertexBytes(&quad,length:MemoryLayout<GPUPreviewQuad>.stride,index:0)
                encoder.setFragmentBytes(&quad,length:MemoryLayout<GPUPreviewQuad>.stride,index:0)
                encoder.setFragmentTexture(read.texture,index:0)
                encoder.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4)
            }
            encoder.endEncoding()
            let reporter=self
            command.addCompletedHandler { command in
                if command.status == .error {
                    let failure=command.error ?? PluginGPUError.executionFailed
                    Task { @MainActor in reporter.onFailure?(image,failure) }
                }
            }
            command.present(drawable); command.commit()
        } catch { onFailure?(image,error) }
    }
    private static func pipeline(device: MTLDevice) throws -> (MTLRenderPipelineState,MTLRenderPipelineState) {
        if let cached=pipelines[device.registryID] { return cached }
        let source="""
        #include <metal_stdlib>
        using namespace metal;
        struct Quad { float2 origin; float2 size; float2 viewport; float2 uvOrigin; float2 uvSize; uint mask; float base; };
        struct Varying { float4 position [[position]]; float2 uv; };
        vertex Varying previewVertex(uint id [[vertex_id]],constant Quad &u [[buffer(0)]]) {
            const float2 p[4]={float2(0,0),float2(1,0),float2(0,1),float2(1,1)};
            float2 pixel=u.origin+p[id]*u.size;
            return {float4(pixel.x/u.viewport.x*2-1,1-pixel.y/u.viewport.y*2,0,1),u.uvOrigin+p[id]*u.uvSize};
        }
        fragment float4 previewChecker(Varying in [[stage_in]],constant Quad &u [[buffer(0)]]) {
            if(u.mask) return float4(float3(u.base),1);
            bool dark=(uint(in.position.x/8)+uint(in.position.y/8))%2;
            return float4(float3(dark ? 0.22:0.3),1);
        }
        fragment float4 previewPixels(Varying in [[stage_in]],texture2d<float> image [[texture(0)]],constant Quad &u [[buffer(0)]]) {
            constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);
            float2 halfPixel=0.5/float2(image.get_width(),image.get_height());
            float4 value=image.sample(s,clamp(in.uv,u.uvOrigin+halfPixel,u.uvOrigin+u.uvSize-halfPixel));
            return u.mask ? float4(float3(value.r),1):value;
        }
        """
        let library=try device.makeLibrary(source:source,options:nil)
        let descriptor=MTLRenderPipelineDescriptor()
        descriptor.vertexFunction=library.makeFunction(name:"previewVertex")
        descriptor.fragmentFunction=library.makeFunction(name:"previewChecker")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        let checker=try device.makeRenderPipelineState(descriptor:descriptor)
        descriptor.fragmentFunction=library.makeFunction(name:"previewPixels")
        let blend=descriptor.colorAttachments[0]!
        blend.isBlendingEnabled=true; blend.sourceRGBBlendFactor = .one; blend.destinationRGBBlendFactor = .oneMinusSourceAlpha
        blend.sourceAlphaBlendFactor = .one; blend.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let pixels=try device.makeRenderPipelineState(descriptor:descriptor)
        pipelines[device.registryID]=(checker,pixels)
        return (checker,pixels)
    }
}
