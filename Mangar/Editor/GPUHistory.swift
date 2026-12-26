import Foundation
import CoreGraphics
import Metal

/// A COW tile version. Foreground editing shares a sealed texture; historical
/// versions acquire compressed backing off the main actor and release GPU pins.
nonisolated final class GPUHistoryTile: @unchecked Sendable {
    private final class WeakVersion {
        weak var value: GPUHistoryTile?
        init(_ value: GPUHistoryTile) { self.value=value }
    }
    private static let registryLock=NSLock()
    private static var registry: [ObjectIdentifier:[WeakVersion]] = [:]
    let id=UUID()
    let target: LayerEditTarget
    let bounds: CGRect
    private let lock=NSLock()
    private var gpu: MTLTexture?
    private weak var originalTexture: MTLTexture?
    private var encoded: Data?
    private var archived: CanvasArchivedTileReference?
    private var backingError: Error?
    private var verifiedBacking=false
    init(texture: MTLTexture, target: LayerEditTarget, bounds: CGRect) {
        self.gpu=texture; self.target=target; self.bounds=bounds
        self.originalTexture=texture
    }
    static func captured(texture: MTLTexture,target: LayerEditTarget,bounds: CGRect) -> GPUHistoryTile {
        registryLock.withLock {
            let key=ObjectIdentifier(texture)
            if let current=registry[key]?.compactMap(\.value).first(where:{$0.originalTexture === texture && $0.target == target && $0.bounds == bounds}) { return current }
            if registry.count > 4096 { registry=registry.filter { $0.value.contains {$0.value?.originalTexture != nil} } }
            let value=GPUHistoryTile(texture:texture,target:target,bounds:bounds)
            registry[key,default:[]].append(WeakVersion(value))
            return value
        }
    }
    init(archived: CanvasArchivedTileReference, target: LayerEditTarget, bounds: CGRect) {
        self.archived=archived; self.target=target; self.bounds=bounds
    }
    init(encoded: Data, target: LayerEditTarget, bounds: CGRect) {
        self.encoded=encoded; self.target=target; self.bounds=bounds
    }
    var resident: MTLTexture? { lock.withLock { gpu } }
    var needsBacking: Bool { lock.withLock { gpu != nil && encoded == nil && archived == nil } }
    var archiveReference: CanvasArchivedTileReference? { lock.withLock { archived } }
    var byteCount: Int { lock.withLock { encoded?.count ?? archived?.byteCount ?? (gpu == nil ? 0 : 256*256*target.bytesPerPixel) } }
    func checkReadable() throws {
        let state=lock.withLock { (gpu,encoded,archived,backingError,verifiedBacking) }
        if state.0 != nil { return }
        if state.4 && state.2 != nil { return }
        if let data=state.1 { guard try TileCodec.decode(data).count == 256*256*target.bytesPerPixel else { throw TileCodec.CodecError.invalidTile }; return }
        if let archive=state.2 { guard try TileCodec.decode(archive.encodedData()).count == 256*256*target.bytesPerPixel else { throw TileCodec.CodecError.invalidTile }; return }
        throw state.3 ?? TileCodec.CodecError.missingBacking
    }
    static func pixels(of texture: MTLTexture) throws -> Data {
        let channels=texture.pixelFormat == .r8Unorm ? 1:4, rowBytes=256*channels
        var data=Data(count:rowBytes*256)
        if texture.storageMode == .shared {
            data.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!,bytesPerRow:rowBytes,
                from:MTLRegionMake2D(0,0,256,256),mipmapLevel:0) }
        } else {
            guard let queue=texture.device.makeCommandQueue(), let command=queue.makeCommandBuffer(),
                  let buffer=texture.device.makeBuffer(length:data.count,options:.storageModeShared),
                  let blit=command.makeBlitCommandEncoder() else { throw TileCodec.CodecError.missingBacking }
            blit.copy(from:texture,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),
                sourceSize:MTLSize(width:256,height:256,depth:1),to:buffer,destinationOffset:0,
                destinationBytesPerRow:rowBytes,destinationBytesPerImage:data.count)
            blit.endEncoding(); command.commit(); command.waitUntilCompleted()
            guard command.status == .completed else { throw command.error ?? TileCodec.CodecError.missingBacking }
            data.withUnsafeMutableBytes { $0.baseAddress!.copyMemory(from:buffer.contents(),byteCount:$0.count) }
        }
        return data
    }
    func pixels() throws -> Data {
        let state=lock.withLock { (gpu,encoded,archived) }
        if let data=state.1 { return try TileCodec.decode(data) }
        if let archive=state.2 { return try TileCodec.decode(archive.encodedData()) }
        if let texture=state.0 { return try Self.pixels(of:texture) }
        throw TileCodec.CodecError.missingBacking
    }
    func texture(device: MTLDevice) throws -> MTLTexture {
        if let resident { return resident }
        let bytes=try pixels()
        guard bytes.count == 256*256*target.bytesPerPixel else { throw TileCodec.CodecError.invalidTile }
        let descriptor=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:target == .mask ? .r8Unorm:.rgba8Unorm,width:256,height:256,mipmapped:false)
        descriptor.storageMode = .shared; descriptor.usage = [.shaderRead,.shaderWrite]
        guard let texture=device.makeTexture(descriptor:descriptor) else { throw TileCodec.CodecError.missingBacking }
        bytes.withUnsafeBytes { texture.replace(region:MTLRegionMake2D(0,0,256,256),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:256*target.bytesPerPixel) }
        return texture
    }
    func compressBacking() throws {
        guard let texture=lock.withLock({ encoded == nil && archived == nil ? gpu:nil }) else { return }
        let data=try TileCodec.encode(Self.pixels(of:texture))
        let reference=try CanvasArchivedTileReference.storing(data)
        lock.withLock { archived=reference; encoded=nil; gpu=nil; backingError=nil; verifiedBacking=true }
    }
    func recordBackingError(_ error: Error) { lock.withLock { backingError=error } }
}

actor GPUHistoryArchiver {
    static let shared=GPUHistoryArchiver()
    private var pending: [GPUHistoryTile] = []
    private var cursor=0
    private var queued=Set<UUID>()
    private var running=false
    private var waiters: [CheckedContinuation<Void,Never>] = []
    func enqueue(_ versions: [GPUHistoryTile]) {
        for version in versions where version.needsBacking && queued.insert(version.id).inserted { pending.append(version) }
        guard !running else { return }
        running=true
        Task { await drain() }
    }
    private func drain() async {
        while cursor < pending.count {
            let version=pending[cursor]; cursor += 1
            await Task.detached(priority:.utility) {
                do { try version.compressBacking() } catch { version.recordBackingError(error) }
            }.value
            queued.remove(version.id)
        }
        pending.removeAll(keepingCapacity:true); cursor=0
        running=false
        let current=waiters; waiters=[]
        for waiter in current { waiter.resume() }
    }
    func flush() async {
        guard running else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

struct GPUTexturePatch {
    var key: TileKey
    var before: GPUHistoryTile?
    var after: GPUHistoryTile?
}
struct GPUTransactionCommand: Codable {
    var label: String
    var beforeLayers: [LayerRecord]
    var afterLayers: [LayerRecord]
    var patches: [GPUTexturePatch]
    var updatesSelection = false
    var beforeSelection: SelectionSnapshot? = nil
    var afterSelection: SelectionSnapshot? = nil
    var versions: [GPUHistoryTile] { patches.flatMap { [$0.before,$0.after].compactMap { $0 } } }
    // Resource handles only live in session history, never in project JSON.
    init(label: String,beforeLayers: [LayerRecord],afterLayers: [LayerRecord],patches: [GPUTexturePatch],
         updatesSelection: Bool = false,beforeSelection: SelectionSnapshot? = nil,afterSelection: SelectionSnapshot? = nil) {
        self.label=label; self.beforeLayers=beforeLayers; self.afterLayers=afterLayers; self.patches=patches
        self.updatesSelection=updatesSelection; self.beforeSelection=beforeSelection; self.afterSelection=afterSelection
    }
    init(from decoder: Decoder) throws { throw DecodingError.dataCorrupted(.init(codingPath:decoder.codingPath,debugDescription:"GPU history is session-local")) }
    func encode(to encoder: Encoder) throws { throw EncodingError.invalidValue(label,.init(codingPath:encoder.codingPath,debugDescription:"GPU history is session-local")) }
}
