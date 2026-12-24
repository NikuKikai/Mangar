import Foundation
import Metal

final class GPUBudget: @unchecked Sendable {
    let maximum: Int
    private let lock = NSLock()
    private var values = PluginGPUCounters()
    init(maximum: Int) { self.maximum=maximum }
    func lease(_ bytes: Int) throws -> GPUAllocationLease {
        try lock.gpuLocked {
            guard bytes > 0, bytes <= maximum-values.allocatedBytes else { throw PluginGPUError.budgetExceeded }
            values.allocatedBytes += bytes
        }
        return GPUAllocationLease(budget:self,bytes:bytes)
    }
    func release(_ bytes: Int) { lock.gpuLocked { values.allocatedBytes -= bytes } }
    func readback(_ bytes: Int) { lock.gpuLocked { values.pixelReadbackBytes += bytes } }
    func upload(_ bytes: Int) { lock.gpuLocked { values.pixelUploadBytes += bytes } }
    func submitted() { lock.gpuLocked { values.submittedCommands += 1 } }
    func metadata(_ bytes: Int) { lock.gpuLocked { values.metadataReadbackBytes += bytes } }
    func storage(_ bytes: Int) { lock.gpuLocked { values.storageUploadBytes += bytes } }
    var counters: PluginGPUCounters { lock.gpuLocked { values } }
}
final class GPUAllocationLease: @unchecked Sendable {
    private let budget: GPUBudget
    private let bytes: Int
    init(budget: GPUBudget, bytes: Int) { self.budget=budget; self.bytes=bytes }
    deinit { budget.release(bytes) }
}
private final class GPUCommandCompletion: @unchecked Sendable {
    private let lock=NSLock()
    private var result: Result<Void,Error>?
    private var waiters: [CheckedContinuation<Void,Error>] = []
    func finish(_ value: Result<Void,Error>) {
        let continuations=lock.gpuLocked { () -> [CheckedContinuation<Void,Error>] in
            result=value; let current=waiters; waiters=[]; return current
        }
        for continuation in continuations { continuation.resume(with:value) }
    }
    func wait() async throws {
        try await withCheckedThrowingContinuation { continuation in
            let ready=lock.gpuLocked { () -> Result<Void,Error>? in
                if let result { return result }
                waiters.append(continuation); return nil
            }
            if let ready { continuation.resume(with:ready) }
        }
    }
}
extension NSLock {
    func gpuLocked<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }; return try body()
    }
}

private final class GPUKernelCache: @unchecked Sendable {
    static let shared = GPUKernelCache()
    private let lock = NSLock()
    private var pipelines: [String:MTLComputePipelineState] = [:]
    private var libraries: [String:MTLLibrary] = [:]
    func pipeline(device: MTLDevice, source: String, function: String) throws -> MTLComputePipelineState {
        try lock.gpuLocked {
            let key = "\(device.registryID):\(function):"+source
            if let pipeline = pipelines[key] { return pipeline }
            let libraryKey="\(device.registryID):"+source
            let library: MTLLibrary
            if let existing=libraries[libraryKey] { library=existing }
            else { library=try device.makeLibrary(source:source,options:nil); libraries[libraryKey]=library }
            guard let entry = library.makeFunction(name:function) else { throw PluginGPUError.executionFailed }
            let pipeline = try device.makeComputePipelineState(function:entry)
            pipelines[key]=pipeline
            return pipeline
        }
    }
}

/// One cancellable job. Only context-owned output can be returned for commit.
/// GPU views must be kept alive until submit returns. Encoders/command buffers
/// cannot escape the synchronous encoding closure, or be committed by a plugin.
public final class PluginGPUContext: @unchecked Sendable {
    public typealias ImageProvider = @Sendable (PluginGPUImageRequest,PluginGPUContext) async throws -> PluginGPUImage
    public typealias LayerBoundsProvider = @Sendable (UUID, PluginPixelTarget, PluginGPUContext) async throws -> PluginRegion?
    public let device: MTLDevice
    public let limits: PluginGPULimits
    let id = UUID()
    let queue: MTLCommandQueue
    let budget: GPUBudget
    private let provider: ImageProvider?
    private let layerBoundsProvider: LayerBoundsProvider?
    private let lock = NSLock()
    private var cancelled = false
    private var pending: [UUID:GPUCommandCompletion] = [:]
    private var failure: Error?
    private var snapshots: [PluginGPUImageRequest:PluginGPUImage] = [:]
    private var constants: [String:PluginGPUReadTexture] = [:]
    private var previewObserver: (@Sendable (PluginGPUImage) async -> Void)?
    private var borrowedSources: [ObjectIdentifier:(MTLTexture,GPUAllocationLease)] = [:]

    public init(device: MTLDevice, commandQueue: MTLCommandQueue? = nil,
                limits: PluginGPULimits = PluginGPULimits(), layerBoundsProvider: LayerBoundsProvider? = nil,
                provider: ImageProvider? = nil) throws {
        guard let queue = commandQueue ?? device.makeCommandQueue(), queue.device.registryID == device.registryID else {
            throw PluginGPUError.allocationFailed
        }
        self.device=device; self.queue=queue; self.limits=limits; self.provider=provider
        self.layerBoundsProvider=layerBoundsProvider
        self.budget=GPUBudget(maximum:limits.maximumBytes)
    }
    public var counters: PluginGPUCounters { budget.counters }
    public func reserveExternalAllocation(bytes: Int) throws -> PluginGPUAllocation {
        try checkCancellation()
        return PluginGPUAllocation(bytes:bytes,lease:try budget.lease(bytes))
    }
    @_spi(Host) public func recordStorageUpload(bytes: Int) { budget.storage(bytes) }
    public func cancel() { lock.gpuLocked { cancelled=true } }
    public func checkCancellation() throws {
        try Task.checkCancellation()
        try lock.gpuLocked {
            if cancelled { throw PluginGPUError.cancelled }
            if let failure { throw failure }
        }
    }
    /// Reuses immutable snapshots across parameter changes, not mutable work.
    public func fork() throws -> PluginGPUContext {
        let context=try PluginGPUContext(device:device,commandQueue:queue,limits:limits,
                                         layerBoundsProvider:layerBoundsProvider,provider:provider)
        context.snapshots=lock.gpuLocked { snapshots }
        return context
    }
    public func setPreviewObserver(_ observer: @escaping @Sendable (PluginGPUImage) async -> Void) {
        lock.gpuLocked { previewObserver=observer }
    }
    public func publishPreviewInput(_ image: PluginGPUImage) async throws {
        try validate(image)
        let observer=lock.gpuLocked { previewObserver }
        await observer?(image)
    }
    public func pipeline(source: String, function: String) throws -> MTLComputePipelineState {
        try checkCancellation()
        return try GPUKernelCache.shared.pipeline(device:device,source:source,function:function)
    }
    public func submit(label: String = "Plugin GPU work",
                       _ encode: @escaping @Sendable (MTLCommandBuffer) throws -> Void) async throws {
        try checkCancellation()
        guard let command = queue.makeCommandBuffer() else { throw PluginGPUError.allocationFailed }
        command.label=label
        try encode(command)
        guard command.status == .notEnqueued else { throw PluginGPUError.executionFailed }
        let token=UUID()
        let completion=GPUCommandCompletion()
        try lock.gpuLocked {
            guard !cancelled else { throw PluginGPUError.cancelled }
            pending[token]=completion
        }
        budget.submitted()
        command.addCompletedHandler { [self, encode] completed in
            defer { withExtendedLifetime(encode) { } }
            let error = completed.status == .completed ? nil : (completed.error ?? PluginGPUError.executionFailed)
            lock.gpuLocked { pending.removeValue(forKey:token); if let error { failure=error } }
            completion.finish(error.map { .failure($0) } ?? .success(()))
        }
        command.commit()
        try await completion.wait()
        try checkCancellation()
    }
    public func waitForGPU() async throws {
        let commands=lock.gpuLocked { Array(pending.values) }
        for command in commands { try await command.wait() }
        try checkCancellation()
    }
    public func requestImage(_ request: PluginGPUImageRequest) async throws -> PluginGPUImage {
        try checkCancellation()
        if let cached=lock.gpuLocked({ snapshots[request] }) {
            let image=cached.contextID == id ? cached : try shareInput(cached)
            lock.gpuLocked { snapshots[request]=image }
            return image
        }
        guard let provider else { throw PluginGPUError.unavailableInput }
        let result=try await provider(request,self)
        try validate(result)
        try await submit(label:"Freeze host GPU input") { _ in }
        lock.gpuLocked { snapshots[request]=result }
        return result
    }

    /// Bounding rectangle of stored pixels that differ from the surface default, in layer-local coordinates.
    /// Nil indicates an empty surface. Older tiles without recorded bounds may contribute their full tile rectangle.
    public func layerBounds(id: UUID, target: PluginPixelTarget = .content) async throws -> PluginRegion? {
        try checkCancellation()
        guard let layerBoundsProvider else { throw PluginGPUError.unavailableInput }
        let bounds = try await layerBoundsProvider(id, target, self)
        try checkCancellation()
        return bounds
    }
    public func validate(_ image: PluginGPUImage) throws {
        try checkCancellation()
        guard image.contextID == id else { throw PluginGPUError.foreignResource }
    }
    func texture(width: Int, height: Int, format: PluginGPUFormat) throws -> (MTLTexture,GPUAllocationLease) {
        try checkCancellation()
        guard width > 0, height > 0, width <= 8192, height <= 8192,
              width <= limits.maximumRegionPixels/height else { throw PluginGPUError.budgetExceeded }
        let lease=try budget.lease(width*height*format.bytesPerPixel)
        let descriptor=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format.metalFormat,width:width,height:height,mipmapped:false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead,.shaderWrite,.renderTarget]
        guard let texture=device.makeTexture(descriptor:descriptor) else { throw PluginGPUError.allocationFailed }
        return (texture,lease)
    }
    /// Host boundary. Snapshots must be immutable or use copy-on-write updates.
    @_spi(Host) public func adoptSnapshot(region: PluginRegion, format: PluginGPUFormat, defaultValue: Float = 0,
                              tiles: [PluginTileCoordinate:MTLTexture],
                              bounds: [PluginTileCoordinate:PluginRegion] = [:]) throws -> PluginGPUImage {
        try checkCancellation()
        guard defaultValue.isFinite, (0...1).contains(defaultValue), format == .coverage8 || defaultValue == 0 else {
            throw PluginGPUError.invalidFormat
        }
        for (coordinate,texture) in tiles {
            guard coordinate.region.intersection(region) != nil, texture.device.registryID == device.registryID,
                  texture.pixelFormat == format.metalFormat, texture.width == 256, texture.height == 256 else {
                throw PluginGPUError.invalidFormat
            }
        }
        let leases=try lock.gpuLocked { () throws -> [ObjectIdentifier:GPUAllocationLease] in
            guard !cancelled else { throw PluginGPUError.cancelled }
            var owners: [ObjectIdentifier:GPUAllocationLease] = [:]
            for texture in tiles.values {
                let key=ObjectIdentifier(texture)
                if let existing=borrowedSources[key] { owners[key]=existing.1 }
                else {
                    let lease=try budget.lease(256*256*format.bytesPerPixel)
                    borrowedSources[key]=(texture,lease); owners[key]=lease
                }
            }
            return owners
        }
        let sealed=bounds.count == tiles.count && bounds.values.allSatisfy {
            $0.x >= region.x && $0.y >= region.y && $0.maxX <= region.maxX && $0.maxY <= region.maxY
        }
        return PluginGPUImage(region:region,format:format,defaultValue:defaultValue,contextID:id,
                              storage:tiles,bounds:bounds,leases:leases,sealedDomain:sealed)
    }
    public func shareInput(_ image: PluginGPUImage) throws -> PluginGPUImage {
        if image.contextID == id { try validate(image); return image }
        return try adoptSnapshot(region:image.region,format:image.format,defaultValue:image.defaultValue,
                          tiles:image.storage,bounds:image.occupiedBounds)
    }
    public func makeOutput(region: PluginRegion, format: PluginGPUFormat = .rgba8PremultipliedSRGB,
                           defaultValue: Float = 0) throws -> PluginGPUOutput {
        try checkCancellation()
        guard defaultValue.isFinite, (0...1).contains(defaultValue), format == .coverage8 || defaultValue == 0 else {
            throw PluginGPUError.invalidFormat
        }
        return PluginGPUOutput(context:self,region:region,format:format,defaultValue:defaultValue)
    }
    public func readTile(_ image: PluginGPUImage, at coordinate: PluginTileCoordinate) async throws -> PluginGPUReadTexture {
        try validate(image)
        if let texture=image.storage[coordinate] { return PluginGPUReadTexture(texture:texture,region:coordinate.region,owners:[image]) }
        let key="\(image.format.rawValue):\(image.defaultValue)"
        if let cached=lock.gpuLocked({ constants[key] }) { return cached.relocated(to:coordinate.region) }
        let value=try await makeConstant(format:image.format,value:image.defaultValue)
        let cached=lock.gpuLocked { () -> PluginGPUReadTexture in
            if let cached=constants[key] { return cached }
            constants[key]=value; return value
        }
        return cached.relocated(to:coordinate.region)
    }
}

public final class PluginGPUOutput: @unchecked Sendable {
    public let region: PluginRegion
    public let format: PluginGPUFormat
    public let defaultValue: Float
    let context: PluginGPUContext
    private let lock=NSLock()
    private var sealed=false
    private var tiles: [PluginTileCoordinate:MTLTexture] = [:]
    private var leases: [PluginTileCoordinate:GPUAllocationLease] = [:]
    init(context: PluginGPUContext, region: PluginRegion, format: PluginGPUFormat, defaultValue: Float) {
        self.context=context; self.region=region; self.format=format; self.defaultValue=defaultValue
    }
    /// The caller writes every pixel inside region. finish clears outside it.
    public func tile(at coordinate: PluginTileCoordinate) throws -> MTLTexture {
        try context.checkCancellation()
        return try lock.gpuLocked {
            guard !sealed else { throw PluginGPUError.sealedOutput }
            guard coordinate.region.intersection(region) != nil else { throw PluginGPUError.invalidRegion }
            if let texture=tiles[coordinate] { return texture }
            let (texture,lease)=try context.texture(width:256,height:256,format:format)
            tiles[coordinate]=texture; leases[coordinate]=lease
            return texture
        }
    }
    public func finish() async throws -> PluginGPUImage {
        let (textures,owners)=try lock.gpuLocked { () throws -> ([PluginTileCoordinate:MTLTexture],[PluginTileCoordinate:GPUAllocationLease]) in
            guard !sealed else { throw PluginGPUError.sealedOutput }
            sealed=true
            return (tiles,leases)
        }
        defer { lock.gpuLocked { tiles.removeAll(); leases.removeAll() } }
        try await context.waitForGPU()
        let measured=try await context.measureAndSeal(textures,region:region,format:format,defaultValue:defaultValue)
        let retained=textures.filter { measured[$0.key] != nil }
        let retainedLeases=Dictionary(uniqueKeysWithValues:retained.map { (ObjectIdentifier($0.value),owners[$0.key]!) })
        return PluginGPUImage(region:region,format:format,defaultValue:defaultValue,contextID:context.id,
            storage:retained,bounds:measured,leases:retainedLeases,sealedDomain:true)
    }
}
