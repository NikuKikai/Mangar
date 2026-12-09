import Foundation
import Metal
import MangarPluginSDK

/// Consumer of the generic tiled GPU API. No editor, storage or preview code.
public struct GrayscalePlugin: NativeGPUImagePlugin, NativeImagePlugin {
    public let descriptor=PluginDescriptor(id:"org.mangar.examples.grayscale",name:"Grayscale",version:"2.0.0",apiVersion:2)
    public let strength: Double
    public init(strength: Double = 1) throws {
        guard strength.isFinite, (0...1).contains(strength) else { throw PluginError.invalidParameter }
        self.strength=strength
    }
    public func process(_ input: PluginGPUInput, context: PluginGPUContext, progress: @escaping PluginProgress) async throws -> PluginGPUResult {
        try context.checkCancellation()
        guard input.target == .content else { throw PluginGPUError.invalidFormat }
        let source=try await context.requestImage(.layer(id:input.source.layerID,target:.content,region:nil))
        guard source.format == .rgba8PremultipliedSRGB else { throw PluginGPUError.invalidFormat }
        try await context.publishPreviewInput(source)
        await progress(0)
        let image: PluginGPUImage
        if strength == 0 { image=source }
        else {
            let pipeline=try context.pipeline(source:Self.kernel,function:"grayscale")
            let output=try context.makeOutput(region:source.region)
            var tiles: [(PluginGPUReadTexture,MTLTexture)] = []
            for coordinate in source.allocatedTiles {
                tiles.append((try await context.readTile(source,at:coordinate),try output.tile(at:coordinate)))
            }
            let bindings=tiles, amount=Float(strength)
            try await context.submit(label:"Grayscale tiled GPU plugin") { command in
                guard let encoder=command.makeComputeCommandEncoder() else { throw PluginGPUError.allocationFailed }
                encoder.setComputePipelineState(pipeline)
                var strength=amount; encoder.setBytes(&strength,length:4,index:0)
                for (input,output) in bindings {
                    encoder.setTexture(input.texture,index:0); encoder.setTexture(output,index:1)
                    encoder.dispatchThreads(MTLSize(width:256,height:256,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:16,depth:1))
                }
                encoder.endEncoding()
            }
            image=try await output.finish()
        }
        await progress(1)
        try context.checkCancellation()
        let primary=input.layers.first {$0.id == input.source.layerID}
        let properties=PluginNewLayerProperties(name:"Grayscale",parentID:primary?.parentID,aboveLayerID:primary?.id,
            z:primary?.z ?? 0,isParallaxEnabled:primary?.isParallaxEnabled ?? false)
        return PluginGPUResult(source:input.source,label:"Grayscale",edits:[.createRasterLayer(id:UUID(),properties:properties,image:image)])
    }

    // Explicit CPU adapter for command-line clients and services. The editor
    // registers the GPU protocol above; this transfer path is never implicit.
    public func process(_ input: PluginInput, progress: @escaping PluginProgress) async throws -> PluginResult {
        guard let device=MTLCreateSystemDefaultDevice() else { throw PluginGPUError.allocationFailed }
        let region=try PluginRegion(x:input.originX,y:input.originY,width:input.image.width,height:input.image.height)
        let buffer=try PluginCPUBuffer(region:region,format:.rgba8PremultipliedSRGB,bytes:Data(input.image.rgba))
        let context=try PluginGPUContext(device:device,provider:{ request,context in
            guard case .layer(let id,.content,_) = request, id == input.source.layerID else { throw PluginGPUError.unavailableInput }
            return try await context.uploadCPU(buffer)
        })
        let invocation=PluginGPUInput(source:input.source,target:.content,layers:[])
        let result=try await process(invocation,context:context,progress:progress)
        var edits: [PluginEdit] = []
        for edit in result.edits {
            guard case .createRasterLayer(_,let properties,let image) = edit else { continue }
            let exported=try await context.exportCPU(image,region:region)
            edits.append(.createRasterLayer(name:properties.name,image:try PluginImage(width:region.width,height:region.height,rgba:Array(exported.bytes)),originX:region.x,originY:region.y))
        }
        return PluginResult(source:input.source,label:result.label,edits:edits)
    }

    private static let kernel="""
    #include <metal_stdlib>
    using namespace metal;
    kernel void grayscale(texture2d<float,access::read> src [[texture(0)]],
                          texture2d<float,access::write> dst [[texture(1)]],
                          constant float &strength [[buffer(0)]],uint2 p [[thread_position_in_grid]]) {
        float4 value=src.read(p);
        float gray=dot(value.rgb,float3(0.2126,0.7152,0.0722));
        dst.write(float4(mix(value.rgb,float3(gray),strength),value.a),p);
    }
    """
}
