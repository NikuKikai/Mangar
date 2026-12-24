import Foundation
import Metal

private let gpuUtilitySource = """
#include <metal_stdlib>
using namespace metal;
kernel void copyImage(texture2d<float,access::read> src [[texture(0)]],
                      texture2d<float,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]) {
    dst.write(src.read(p),p);
}
kernel void clearImage(texture2d<float,access::write> out [[texture(0)]], constant float &value [[buffer(0)]],
                       uint2 p [[thread_position_in_grid]]) {
    if(p.x<out.get_width() && p.y<out.get_height()) out.write(float4(value),p);
}
struct ClearRegion { int2 origin; int2 minimum; int2 maximum; float value; };
kernel void clearImageRegion(texture2d<float,access::write> out [[texture(0)]],
                             constant ClearRegion &u [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    int2 world=int2(p)+u.origin;
    out.write(float4(all(world>=u.minimum) && all(world<u.maximum) ? u.value : 0.0),p);
}
// mapping: source tile origin, requested origin, dispatch destination offset,
// image extent, edge mode. All arithmetic stays tile/region local.
struct Gather { int2 tile; int2 request; int2 destination; int2 minimum; int2 maximum; uint clampEdge; };
kernel void gatherImage(texture2d<float,access::read> src [[texture(0)]],
                        texture2d<float,access::write> dst [[texture(1)]],
                        constant Gather &u [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    int2 dest=int2(p)+u.destination;
    int2 world=dest+u.request;
    if(u.clampEdge) world=clamp(world,u.minimum,u.maximum-1);
    int2 local=world-u.tile;
    dst.write(src.read(uint2(local)),uint2(dest));
}
struct Seal { int2 tile; int2 minimum; int2 maximum; uint mask; float base; };
inline void mergeMeasured(uint4 value,uint bad,device atomic_uint *bounds) {
    if(value.x<value.z && value.y<value.w) {
        atomic_fetch_min_explicit(bounds,value.x,memory_order_relaxed);
        atomic_fetch_min_explicit(bounds+1,value.y,memory_order_relaxed);
        atomic_fetch_max_explicit(bounds+2,value.z,memory_order_relaxed);
        atomic_fetch_max_explicit(bounds+3,value.w,memory_order_relaxed);
    }
    if(bad) atomic_store_explicit(bounds+4,1,memory_order_relaxed);
}
kernel void sealImage(texture2d<float,access::read_write> image [[texture(0)]],
                      constant Seal &u [[buffer(0)]], device atomic_uint *bounds [[buffer(1)]],
                      uint2 p [[thread_position_in_grid]], uint linear [[thread_index_in_threadgroup]],
                      uint lane [[thread_index_in_simdgroup]], uint group [[simdgroup_index_in_threadgroup]],
                      uint width [[threads_per_simdgroup]],uint groups [[simdgroups_per_threadgroup]]) {
    int2 world=u.tile+int2(p);
    uint4 value=uint4(256,256,0,0); uint bad=0;
    if(any(world<u.minimum)||any(world>=u.maximum)) image.write(float4(u.base),p);
    else {
        float4 v=image.read(p);
        bad=!u.mask && any(v.rgb>v.a+0.5/255.0);
        bool occupied=u.mask ? abs(v.r-u.base)>0.5/255.0 : v.a>0;
        if(occupied) value=uint4(p.x,p.y,p.x+1,p.y+1);
    }
#if GPU_SIMD_REDUCTION
    threadgroup uint4 partial[32]; threadgroup uint errors[32];
    value=uint4(simd_min(value.x),simd_min(value.y),simd_max(value.z),simd_max(value.w));
    bad=simd_max(bad);
    if(lane==0) { partial[group]=value; errors[group]=bad; }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if(group==0) {
        value=uint4(256,256,0,0); bad=0;
        for(uint i=lane;i<groups;i+=width) {
            value.xy=min(value.xy,partial[i].xy); value.zw=max(value.zw,partial[i].zw); bad|=errors[i];
        }
        value=uint4(simd_min(value.x),simd_min(value.y),simd_max(value.z),simd_max(value.w));
        bad=simd_max(bad);
        if(lane==0) mergeMeasured(value,bad,bounds);
    }
#else
    threadgroup uint4 partial[256]; threadgroup uint errors[256];
    partial[linear]=value; errors[linear]=bad;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for(uint stride=128;stride>0;stride>>=1) {
        if(linear<stride) {
            partial[linear].xy=min(partial[linear].xy,partial[linear+stride].xy);
            partial[linear].zw=max(partial[linear].zw,partial[linear+stride].zw);
            errors[linear]|=errors[linear+stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if(linear==0) mergeMeasured(partial[0],errors[0],bounds);
#endif
}
struct Patch { int2 tile; int2 minimum; int2 maximum; uint over; uint coverageOnly; };
kernel void applyPatch(texture2d<float,access::read> src [[texture(0)]],
                       texture2d<float,access::read> base [[texture(1)]],
                       texture2d<float,access::read> selection [[texture(2)]],
                       texture2d<float,access::write> out [[texture(3)]],
                       constant Patch &u [[buffer(0)]],uint2 p [[thread_position_in_grid]]) {
    float4 old=base.read(p), value=src.read(p);
    int2 world=u.tile+int2(p);
    float coverage=selection.read(p).r;
    if(any(world<u.minimum)||any(world>=u.maximum)) coverage=0;
    if(u.coverageOnly) out.write(value*coverage,p);
    else if(u.over) out.write(value*coverage+old*(1-value.a*coverage),p);
    else out.write(mix(old,value,coverage),p);
}
"""

private func utilitySource(device: MTLDevice) -> String {
    let native=device.supportsFamily(.apple7) || device.supportsFamily(.mac2)
    return "#define GPU_SIMD_REDUCTION \(native ? 1:0)\n"+gpuUtilitySource
}

private struct GatherUniforms {
    var tile: SIMD2<Int32>
    var request: SIMD2<Int32>
    var destination: SIMD2<Int32>
    var minimum: SIMD2<Int32>
    var maximum: SIMD2<Int32>
    var clampEdge: UInt32
}

private struct ClearRegionUniforms {
    var origin: SIMD2<Int32>
    var minimum: SIMD2<Int32>
    var maximum: SIMD2<Int32>
    var value: Float
}
private struct SealUniforms {
    var tile: SIMD2<Int32>
    var minimum: SIMD2<Int32>
    var maximum: SIMD2<Int32>
    var mask: UInt32
    var base: Float
}
private struct PatchUniforms {
    var tile: SIMD2<Int32>
    var minimum: SIMD2<Int32>
    var maximum: SIMD2<Int32>
    var over: UInt32
    var coverageOnly: UInt32
}

extension PluginGPUContext {
    public func view(_ image: PluginGPUImage, region: PluginRegion) throws -> PluginGPUImage {
        try validate(image)
        guard region.x >= image.region.x, region.y >= image.region.y,
              region.maxX <= image.region.maxX, region.maxY <= image.region.maxY else { throw PluginGPUError.invalidRegion }
        let tiles=image.storage.filter { $0.key.region.intersection(region) != nil }
        let bounds=image.occupiedBounds.filter { tiles[$0.key] != nil }
        let sealed=bounds.count == tiles.count && bounds.values.allSatisfy {
            $0.x >= region.x && $0.y >= region.y && $0.maxX <= region.maxX && $0.maxY <= region.maxY
        }
        let retained=Set(tiles.values.map(ObjectIdentifier.init))
        return PluginGPUImage(region:region,format:image.format,defaultValue:image.defaultValue,contextID:id,
            storage:tiles,bounds:bounds,leases:image.leases.filter { retained.contains($0.key) },sealedDomain:sealed)
    }
    /// Produces independent clipped tiles only when a logical ROI view requires
    /// it. Already sealed outputs are promoted by reference without a copy.
    public func materialize(_ image: PluginGPUImage) async throws -> PluginGPUImage {
        try validate(image)
        if image.sealedDomain { return image }
        let output=try makeOutput(region:image.region,format:image.format,defaultValue:image.defaultValue)
        let pipeline=try pipeline(source:utilitySource(device:device),function:"copyImage")
        let work=try image.readOnlyTiles.map { coordinate,source in (source,try output.tile(at:coordinate)) }
        try await submit(label:"Seal logical GPU region") { command in
            guard let encoder=command.makeComputeCommandEncoder() else { throw PluginGPUError.allocationFailed }
            encoder.setComputePipelineState(pipeline)
            for (source,target) in work {
                encoder.setTexture(source.texture,index:0); encoder.setTexture(target,index:1)
                encoder.dispatchThreads(MTLSize(width:256,height:256,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:16,depth:1))
            }
            encoder.endEncoding()
        }
        return try await output.finish()
    }
    func makeConstant(format: PluginGPUFormat, value: Float) async throws -> PluginGPUReadTexture {
        let (texture,lease)=try texture(width:256,height:256,format:format)
        let pipeline=try pipeline(source:utilitySource(device:device),function:"clearImage")
        try await submit(label:"Plugin implicit tile") { command in
            guard let encoder=command.makeComputeCommandEncoder() else { throw PluginGPUError.allocationFailed }
            encoder.setComputePipelineState(pipeline); encoder.setTexture(texture,index:0)
            var fill=value; encoder.setBytes(&fill,length:4,index:0)
            encoder.dispatchThreads(MTLSize(width:256,height:256,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:16,depth:1))
            encoder.endEncoding()
        }
        return PluginGPUReadTexture(texture:texture,region:try PluginRegion(x:0,y:0,width:256,height:256),owners:[lease])
    }

    /// GPU-only bridge for framework outputs (Core ML/MPS/CI/compositor).
    public func importTexture(_ source: MTLTexture, region: PluginRegion,
                              format: PluginGPUFormat = .rgba8PremultipliedSRGB) async throws -> PluginGPUImage {
        guard source.device.registryID == device.registryID, source.width == region.width, source.height == region.height,
              source.pixelFormat == format.metalFormat || (format == .rgba8PremultipliedSRGB && source.pixelFormat == .bgra8Unorm) else {
            throw PluginGPUError.invalidFormat
        }
        let output=try makeOutput(region:region,format:format)
        let pipeline=try pipeline(source:utilitySource(device:device),function:"gatherImage")
        let targets=try region.tileCoordinates(maximumCount:limits.maximumBytes/(256*256*format.bytesPerPixel)).map {
            ($0,try output.tile(at:$0))
        }
        try await submit(label:"Import GPU framework result") { command in
            guard let encoder=command.makeComputeCommandEncoder() else { throw PluginGPUError.allocationFailed }
            encoder.setComputePipelineState(pipeline)
            for (coordinate,target) in targets {
                let draw=coordinate.region.intersection(region)!
                var u=GatherUniforms(tile:SIMD2(Int32(region.x),Int32(region.y)),
                    request:SIMD2(Int32(coordinate.x*256),Int32(coordinate.y*256)),
                    destination:SIMD2(Int32(draw.x-coordinate.x*256),Int32(draw.y-coordinate.y*256)),
                    minimum:SIMD2(Int32(region.x),Int32(region.y)),maximum:SIMD2(Int32(region.maxX),Int32(region.maxY)),clampEdge:0)
                encoder.setTexture(source,index:0); encoder.setTexture(target,index:1)
                encoder.setBytes(&u,length:MemoryLayout<GatherUniforms>.stride,index:0)
                encoder.dispatchThreads(MTLSize(width:draw.width,height:draw.height,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:16,depth:1))
            }
            encoder.endEncoding()
        }
        return try await output.finish()
    }

    /// Metadata-only overlay of complete changed tiles. Unchanged GPU resources
    /// are shared, not copied. Patch must already preserve partial-tile borders.
    public func overlay(_ patch: PluginGPUImage, on base: PluginGPUImage) throws -> PluginGPUImage {
        try validate(patch); try validate(base)
        guard patch.format == base.format, patch.defaultValue == base.defaultValue, patch.region.x%256 == 0, patch.region.y%256 == 0,
              patch.region.width%256 == 0, patch.region.height%256 == 0 else { throw PluginGPUError.invalidRegion }
        return try overlayTiles(patch,coordinates:Set(patch.region.tileCoordinates(maximumCount:limits.maximumBytes/(256*256*patch.format.bytesPerPixel))),on:base)
    }

    /// Replaces an explicit sparse set of complete tile versions, including
    /// implicit empty/default tiles. Other tiles inside the bounding box survive.
    public func overlayTiles(_ patch: PluginGPUImage, coordinates: Set<PluginTileCoordinate>,
                             on base: PluginGPUImage) throws -> PluginGPUImage {
        try validate(patch); try validate(base)
        guard patch.sealedDomain, patch.format == base.format, patch.defaultValue == base.defaultValue,
              coordinates.count <= limits.maximumBytes/(256*256*patch.format.bytesPerPixel),
              coordinates.allSatisfy({ $0.region.intersection(patch.region) != nil }) else { throw PluginGPUError.invalidRegion }
        var tiles=base.storage, bounds=base.occupiedBounds
        for coordinate in coordinates {
            tiles.removeValue(forKey:coordinate); bounds.removeValue(forKey:coordinate)
            tiles[coordinate]=patch.storage[coordinate]; bounds[coordinate]=patch.occupiedBounds[coordinate]
        }
        let region=try PluginRegion(x:min(base.region.x,patch.region.x),y:min(base.region.y,patch.region.y),
            width:max(base.region.maxX,patch.region.maxX)-min(base.region.x,patch.region.x),
            height:max(base.region.maxY,patch.region.maxY)-min(base.region.y,patch.region.y))
        var leases=base.leases
        leases.merge(patch.leases) { _,new in new }
        let retained=Set(tiles.values.map(ObjectIdentifier.init))
        leases=leases.filter { retained.contains($0.key) }
        return PluginGPUImage(region:region,format:base.format,defaultValue:base.defaultValue,contextID:id,
            storage:tiles,bounds:bounds,leases:leases,sealedDomain:base.sealedDomain && patch.sealedDomain)
    }

    /// Assembles a bounded region (including a filter halo) entirely on GPU.
    /// Transparent gaps and negative coordinates retain their sparse meaning.
    public func readRegion(_ image: PluginGPUImage, region: PluginRegion,
                           edge: PluginEdgeMode = .transparent) async throws -> PluginGPUReadTexture {
        try validate(image)
        let (target,lease)=try texture(width:region.width,height:region.height,format:image.format)
        let needsTransparentBorder = edge == .transparent && image.defaultValue != 0 && image.region.intersection(region) != region
        let clear=try pipeline(source:utilitySource(device:device),function:needsTransparentBorder ? "clearImageRegion":"clearImage")
        let gather=try pipeline(source:utilitySource(device:device),function:"gatherImage")
        let sources = try regionSources(image, region: region, edge: edge)
        try await submit(label:"Plugin region and halo") { command in
            guard let encoder=command.makeComputeCommandEncoder() else { throw PluginGPUError.allocationFailed }
            encoder.setComputePipelineState(clear); encoder.setTexture(target,index:0)
            if needsTransparentBorder {
                var border = ClearRegionUniforms(origin:SIMD2(Int32(region.x),Int32(region.y)),
                    minimum:SIMD2(Int32(image.region.x),Int32(image.region.y)),
                    maximum:SIMD2(Int32(image.region.maxX),Int32(image.region.maxY)),value:image.defaultValue)
                encoder.setBytes(&border,length:MemoryLayout<ClearRegionUniforms>.stride,index:0)
            } else {
                var value=image.defaultValue
                encoder.setBytes(&value,length:4,index:0)
            }
            encoder.dispatchThreads(MTLSize(width:region.width,height:region.height,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:16,depth:1))
            encoder.memoryBarrier(scope:.textures)
            encoder.setComputePipelineState(gather)
            for (coordinate,source) in sources {
                guard let visible=coordinate.region.intersection(image.region) else { continue }
                var x0=visible.x, y0=visible.y, x1=visible.maxX, y1=visible.maxY
                if edge == .clamp {
                    if x0 == image.region.x { x0=min(x0,region.x) }
                    if y0 == image.region.y { y0=min(y0,region.y) }
                    if x1 == image.region.maxX { x1=max(x1,region.maxX) }
                    if y1 == image.region.maxY { y1=max(y1,region.maxY) }
                }
                x0=max(x0,region.x); y0=max(y0,region.y)
                x1=min(x1,region.maxX); y1=min(y1,region.maxY)
                guard x1>x0, y1>y0 else { continue }
                var uniforms=GatherUniforms(tile:SIMD2(Int32(coordinate.x*256),Int32(coordinate.y*256)),
                    request:SIMD2(Int32(region.x),Int32(region.y)),destination:SIMD2(Int32(x0-region.x),Int32(y0-region.y)),
                    minimum:SIMD2(Int32(image.region.x),Int32(image.region.y)),maximum:SIMD2(Int32(image.region.maxX),Int32(image.region.maxY)),clampEdge:edge == .clamp ? 1:0)
                encoder.setTexture(source,index:0); encoder.setTexture(target,index:1)
                encoder.setBytes(&uniforms,length:MemoryLayout<GatherUniforms>.stride,index:0)
                encoder.dispatchThreads(MTLSize(width:x1-x0,height:y1-y0,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:16,depth:1))
            }
            encoder.endEncoding()
        }
        return PluginGPUReadTexture(texture:target,region:region,owners:[image,lease])
    }

    private func regionSources(_ image: PluginGPUImage, region: PluginRegion,
                               edge: PluginEdgeMode) throws -> [PluginTileCoordinate: MTLTexture] {
        let sampled: PluginRegion
        switch edge {
        case .transparent:
            guard let overlap = image.region.intersection(region) else { return [:] }
            sampled = overlap
        case .clamp:
            // A request entirely outside the image still reads its nearest edge tile.
            let x0 = min(max(region.x, image.region.x), image.region.maxX - 1)
            let x1 = min(max(region.maxX - 1, image.region.x), image.region.maxX - 1)
            let y0 = min(max(region.y, image.region.y), image.region.maxY - 1)
            let y1 = min(max(region.maxY - 1, image.region.y), image.region.maxY - 1)
            sampled = try PluginRegion(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
        }
        // Iterate the populated tiles for a wide or sparse region. Otherwise use
        // direct lookups so a small halo request need not scan the entire image.
        guard let coordinates = try? sampled.tileCoordinates(maximumCount: image.storage.count) else {
            return image.storage
        }
        var result: [PluginTileCoordinate: MTLTexture] = [:]
        for coordinate in coordinates { result[coordinate] = image.storage[coordinate] }
        return result
    }

    func measureAndSeal(_ textures: [PluginTileCoordinate:MTLTexture], region: PluginRegion,
                        format: PluginGPUFormat, defaultValue: Float) async throws -> [PluginTileCoordinate:PluginRegion] {
        guard !textures.isEmpty else { return [:] }
        let pipeline=try pipeline(source:utilitySource(device:device),function:"sealImage")
        var measurements: [PluginTileCoordinate:MTLBuffer] = [:]
        for coordinate in textures.keys {
            let initial: [UInt32]=[256,256,0,0,0]
            guard let buffer=device.makeBuffer(bytes:initial,length:20,options:.storageModeShared) else { throw PluginGPUError.allocationFailed }
            measurements[coordinate]=buffer
        }
        let buffers=measurements
        try await submit(label:"Validate and seal plugin output") { command in
            guard let encoder=command.makeComputeCommandEncoder() else { throw PluginGPUError.allocationFailed }
            encoder.setComputePipelineState(pipeline)
            for (coordinate,texture) in textures {
                var uniforms=SealUniforms(tile:SIMD2(Int32(coordinate.x*256),Int32(coordinate.y*256)),
                    minimum:SIMD2(Int32(region.x),Int32(region.y)),maximum:SIMD2(Int32(region.maxX),Int32(region.maxY)),
                    mask:format == .coverage8 ? 1:0,base:defaultValue)
                encoder.setTexture(texture,index:0); encoder.setBuffer(buffers[coordinate],offset:0,index:1)
                encoder.setBytes(&uniforms,length:MemoryLayout<SealUniforms>.stride,index:0)
                encoder.dispatchThreads(MTLSize(width:256,height:256,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:16,depth:1))
            }
            encoder.endEncoding()
        }
        var result: [PluginTileCoordinate:PluginRegion] = [:]
        budget.metadata(buffers.count*20)
        for (coordinate,buffer) in buffers {
            let values=buffer.contents().bindMemory(to:UInt32.self,capacity:5)
            guard values[4] == 0 else { throw PluginGPUError.invalidPixels }
            if values[0]<values[2], values[1]<values[3] {
                result[coordinate]=try PluginRegion(x:coordinate.x*256+Int(values[0]),y:coordinate.y*256+Int(values[1]),
                    width:Int(values[2]-values[0]),height:Int(values[3]-values[1]))
            }
        }
        return result
    }

    /// Only this explicit API reads image pixels back to CPU (for services,
    /// codecs or CPU-only libraries). It is never used by GPU preview/commit.
    public func exportCPU(_ image: PluginGPUImage, region requested: PluginRegion? = nil,
                          edge: PluginEdgeMode = .transparent) async throws -> PluginCPUBuffer {
        try validate(image)
        let region = requested ?? image.region
        let rowBytes=region.width*image.format.bytesPerPixel
        guard rowBytes <= PluginImage.maximumByteCount/region.height else { throw PluginError.imageTooLarge }
        let read=try await readRegion(image,region:region,edge:edge)
        var data=Data(count:rowBytes*region.height)
        data.withUnsafeMutableBytes { raw in
            read.texture.getBytes(raw.baseAddress!,bytesPerRow:rowBytes,from:MTLRegionMake2D(0,0,region.width,region.height),mipmapLevel:0)
        }
        budget.readback(data.count)
        return try PluginCPUBuffer(region:region,format:image.format,bytes:data)
    }
    public func uploadCPU(_ buffer: PluginCPUBuffer) async throws -> PluginGPUImage {
        let output=try makeOutput(region:buffer.region,format:buffer.format)
        let bytesPerPixel=buffer.format.bytesPerPixel
        for coordinate in try buffer.region.tileCoordinates(maximumCount:limits.maximumBytes/(256*256*bytesPerPixel)) {
            try checkCancellation()
            let target=try output.tile(at:coordinate)
            let rect=coordinate.region.intersection(buffer.region)!
            buffer.bytes.withUnsafeBytes { raw in
                let offset=((rect.y-buffer.region.y)*buffer.region.width+rect.x-buffer.region.x)*bytesPerPixel
                target.replace(region:MTLRegionMake2D(rect.x-coordinate.x*256,rect.y-coordinate.y*256,rect.width,rect.height),mipmapLevel:0,
                    withBytes:raw.baseAddress!.advanced(by:offset),bytesPerRow:buffer.bytesPerRow)
            }
        }
        budget.upload(buffer.bytes.count)
        return try await output.finish()
    }

    /// GPU selection and ROI merge. Neighbourhood algorithms can return an
    /// expanded image while writes preserve every pixel outside its region.
    public func applying(_ patch: PluginGPUImage, over base: PluginGPUImage?,
                         selection: PluginGPUImage? = nil, blend: PluginPixelBlend = .replace) async throws -> PluginGPUImage {
        try validate(patch)
        if let base { try validate(base); guard base.format == patch.format else { throw PluginGPUError.invalidFormat } }
        if let selection { try validate(selection); guard selection.format == .coverage8 else { throw PluginGPUError.invalidFormat } }
        if base == nil && selection == nil { return try await materialize(patch) }
        if base == nil, let selection, selection.defaultValue == 1, selection.storage.isEmpty { return try await materialize(patch) }
        if base == nil, selection != nil, patch.format != .rgba8PremultipliedSRGB { throw PluginGPUError.invalidFormat }
        let coordinates=try patch.region.tileCoordinates(maximumCount:limits.maximumBytes/(256*256*patch.format.bytesPerPixel))
        let x0=Int(floor(Double(patch.region.x)/256))*256, y0=Int(floor(Double(patch.region.y)/256))*256
        let x1=(Int(floor(Double(patch.region.maxX-1)/256))+1)*256, y1=(Int(floor(Double(patch.region.maxY-1)/256))+1)*256
        let outputRegion = base == nil ? patch.region : try PluginRegion(x:x0,y:y0,width:x1-x0,height:y1-y0)
        let output=try makeOutput(region:outputRegion,format:patch.format,defaultValue:base?.defaultValue ?? patch.defaultValue)
        let pipeline=try pipeline(source:utilitySource(device:device),function:"applyPatch")
        let empty=try adoptSnapshot(region:outputRegion,format:patch.format,tiles:[:])
        let full=try adoptSnapshot(region:outputRegion,format:.coverage8,defaultValue:1,tiles:[:])
        var work: [(PluginTileCoordinate,PluginGPUReadTexture,PluginGPUReadTexture,PluginGPUReadTexture,MTLTexture)] = []
        for coordinate in coordinates {
            let source=try await readTile(patch,at:coordinate)
            let background: PluginGPUReadTexture
            if let base { background=try await readTile(base,at:coordinate) }
            else { background=try await readTile(empty,at:coordinate) }
            let mask: PluginGPUReadTexture
            if let selection { mask=try await readTile(selection,at:coordinate) }
            else { mask=try await readTile(full,at:coordinate) }
            work.append((coordinate,source,background,mask,try output.tile(at:coordinate)))
        }
        let bindings=work
        try await submit(label:"Plugin selection and region merge") { command in
            guard let encoder=command.makeComputeCommandEncoder() else { throw PluginGPUError.allocationFailed }
            encoder.setComputePipelineState(pipeline)
            for (coordinate,source,background,mask,target) in bindings {
                var u=PatchUniforms(tile:SIMD2(Int32(coordinate.x*256),Int32(coordinate.y*256)),
                    minimum:SIMD2(Int32(patch.region.x),Int32(patch.region.y)),maximum:SIMD2(Int32(patch.region.maxX),Int32(patch.region.maxY)),
                    over:blend == .sourceOver ? 1:0,coverageOnly:base == nil ? 1:0)
                encoder.setTexture(source.texture,index:0); encoder.setTexture(background.texture,index:1)
                encoder.setTexture(mask.texture,index:2); encoder.setTexture(target,index:3)
                encoder.setBytes(&u,length:MemoryLayout<PatchUniforms>.stride,index:0)
                encoder.dispatchThreads(MTLSize(width:256,height:256,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:16,depth:1))
            }
            encoder.endEncoding()
        }
        return try await output.finish()
    }
}
