import Foundation
import Metal

public enum PluginGPUError: Error, Equatable {
    case invalidRegion, invalidFormat, foreignResource, sealedOutput, cancelled
    case budgetExceeded, allocationFailed, executionFailed, invalidPixels, unavailableInput
}

/// Signed layer-local pixels. Arithmetic is bounded before crossing the GPU ABI.
public struct PluginRegion: Sendable, Hashable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int
    public var maxX: Int { x+width }
    public var maxY: Int { y+height }
    public init(x: Int, y: Int, width: Int, height: Int) throws {
        let limit = 1_073_741_824
        guard (-limit...limit).contains(x), (-limit...limit).contains(y),
              width > 0, height > 0, width <= limit, height <= limit,
              x+width <= limit, y+height <= limit else { throw PluginGPUError.invalidRegion }
        self.x=x; self.y=y; self.width=width; self.height=height
    }
    public func intersection(_ other: Self) -> Self? {
        let x0=max(x,other.x), y0=max(y,other.y), x1=min(maxX,other.maxX), y1=min(maxY,other.maxY)
        guard x1>x0, y1>y0 else { return nil }
        return try? Self(x:x0,y:y0,width:x1-x0,height:y1-y0)
    }
    public func expanded(by halo: Int) throws -> Self {
        guard halo >= 0, halo <= 1_000_000 else { throw PluginGPUError.invalidRegion }
        return try Self(x:x-halo,y:y-halo,width:width+halo*2,height:height+halo*2)
    }
    public func tileCoordinates(maximumCount: Int = 4096) throws -> [PluginTileCoordinate] {
        let x0=Int(floor(Double(x)/256)), y0=Int(floor(Double(y)/256))
        let x1=Int(floor(Double(maxX-1)/256)), y1=Int(floor(Double(maxY-1)/256))
        guard Double(x1-x0+1)*Double(y1-y0+1) <= Double(maximumCount) else { throw PluginGPUError.budgetExceeded }
        return (y0...y1).flatMap { y in (x0...x1).map { try! PluginTileCoordinate(x:$0,y:y) } }
    }
}

public struct PluginTileCoordinate: Sendable, Hashable {
    public let x: Int
    public let y: Int
    public init(x: Int, y: Int) throws {
        guard (-4_194_304..<4_194_304).contains(x), (-4_194_304..<4_194_304).contains(y) else { throw PluginGPUError.invalidRegion }
        self.x=x; self.y=y
    }
    public var region: PluginRegion { try! PluginRegion(x:x*256,y:y*256,width:256,height:256) }
}

public enum PluginGPUFormat: String, Sendable {
    case rgba8PremultipliedSRGB, coverage8
    public var metalFormat: MTLPixelFormat { self == .coverage8 ? .r8Unorm : .rgba8Unorm }
    public var bytesPerPixel: Int { self == .coverage8 ? 1 : 4 }
}
public enum PluginPixelTarget: String, Sendable, Hashable { case content, mask }
public enum PluginEdgeMode: Sendable {
    /// Pixels outside the image are zero. Missing tiles inside it keep the image's default value.
    case transparent
    /// Pixels outside the image sample its nearest edge pixel.
    case clamp
}
public enum PluginPixelBlend: Sendable { case replace, sourceOver }

public struct PluginGPULimits: Sendable {
    public let maximumBytes: Int
    public let maximumRegionPixels: Int
    public init(maximumBytes: Int = 256*1024*1024, maximumRegionPixels: Int = 16_777_216) {
        self.maximumBytes=max(256*256*4,maximumBytes)
        self.maximumRegionPixels=max(1,maximumRegionPixels)
    }
}

public struct PluginGPUCounters: Sendable {
    public var allocatedBytes = 0
    public var pixelReadbackBytes = 0
    public var pixelUploadBytes = 0
    public var submittedCommands = 0
    public var metadataReadbackBytes = 0
    public var storageUploadBytes = 0
    public init() { }
}

/// Accounts for a temporary framework/compositor allocation outside the SDK
/// allocator. Retain until the external GPU work and its import have completed.
public final class PluginGPUAllocation: @unchecked Sendable {
    public let bytes: Int
    private let lease: GPUAllocationLease
    init(bytes: Int,lease: GPUAllocationLease) { self.bytes=bytes; self.lease=lease }
}

/// Read-only by contract. Native modules are trusted; Metal is not a sandbox.
/// Do not retain encoders or write this texture. Use a context-owned output.
public struct PluginGPUReadTexture: @unchecked Sendable {
    public let texture: MTLTexture
    public let region: PluginRegion
    private let owners: [AnyObject]
    init(texture: MTLTexture, region: PluginRegion, owners: [AnyObject] = []) {
        self.texture=texture; self.region=region; self.owners=owners
    }
    func relocated(to region: PluginRegion) -> Self { Self(texture:texture,region:region,owners:owners) }
}

/// Published images are immutable, sparse, context-owned GPU resources.
public final class PluginGPUImage: @unchecked Sendable {
    public let region: PluginRegion
    public let format: PluginGPUFormat
    public let defaultValue: Float
    public var allocatedTiles: [PluginTileCoordinate] { Array(storage.keys) }
    public var readOnlyTiles: [PluginTileCoordinate:PluginGPUReadTexture] {
        Dictionary(uniqueKeysWithValues:storage.map { coordinate,texture in
            (coordinate,PluginGPUReadTexture(texture:texture,region:coordinate.region,owners:[self]))
        })
    }
    public let occupiedBounds: [PluginTileCoordinate:PluginRegion]
    let contextID: UUID
    let storage: [PluginTileCoordinate:MTLTexture]
    let leases: [ObjectIdentifier:GPUAllocationLease]
    let sealedDomain: Bool
    init(region: PluginRegion, format: PluginGPUFormat, defaultValue: Float, contextID: UUID,
         storage: [PluginTileCoordinate:MTLTexture], bounds: [PluginTileCoordinate:PluginRegion], leases: [ObjectIdentifier:GPUAllocationLease], sealedDomain: Bool = false) {
        self.region=region; self.format=format; self.defaultValue=defaultValue; self.contextID=contextID
        self.storage=storage; self.occupiedBounds=bounds; self.leases=leases
        self.sealedDomain=sealedDomain
    }
}

public struct PluginLayerDescriptor: Sendable {
    public let id: UUID
    public let name: String
    public let parentID: UUID?
    public let isRaster: Bool
    public let hasMask: Bool
    public let isLocked: Bool
    public let z: Int
    public let isParallaxEnabled: Bool
    public init(id: UUID, name: String, parentID: UUID?, isRaster: Bool, hasMask: Bool, isLocked: Bool,
                z: Int = 0,isParallaxEnabled: Bool = false) {
        self.id=id; self.name=name; self.parentID=parentID; self.isRaster=isRaster; self.hasMask=hasMask; self.isLocked=isLocked
        self.z=z; self.isParallaxEnabled=isParallaxEnabled
    }
}
public struct PluginPoint: Sendable, Hashable {
    public let x: Double
    public let y: Double
    public init(x: Double = 0,y: Double = 0) { self.x=x; self.y=y }
}
public enum PluginLayerBlendMode: String, Sendable {
    case normal, multiply, screen, overlay, darken, lighten, softLight, hardLight, difference, add
}
public struct PluginNewLayerProperties: Sendable {
    public let name: String
    public let parentID: UUID?
    public let aboveLayerID: UUID?
    public let opacity: Double
    public let blendMode: PluginLayerBlendMode
    public let z: Int
    public let isParallaxEnabled: Bool
    public let hasMask: Bool
    public init(name: String,parentID: UUID? = nil,aboveLayerID: UUID? = nil,opacity: Double = 1,
                blendMode: PluginLayerBlendMode = .normal,z: Int = 0,isParallaxEnabled: Bool = false,hasMask: Bool = false) {
        self.name=name; self.parentID=parentID; self.aboveLayerID=aboveLayerID; self.opacity=opacity
        self.blendMode=blendMode; self.z=z; self.isParallaxEnabled=isParallaxEnabled; self.hasMask=hasMask
    }
}

public enum PluginGPUImageRequest: Sendable, Hashable {
    case layer(id: UUID, target: PluginPixelTarget, region: PluginRegion?)
    case selection(layerID: UUID, region: PluginRegion)
    case selectionTranslated(offset: PluginPoint,region: PluginRegion)
    case composite(region: PluginRegion)
}

public struct PluginGPUInput: Sendable {
    public let source: PluginSource
    public let target: PluginPixelTarget
    public let layers: [PluginLayerDescriptor]
    public let hasSelection: Bool
    public let selectionBounds: PluginRegion?
    public let layerOffsets: [UUID:PluginPoint]
    public let parallaxUnitOffset: PluginPoint
    /// Canvas bounds in page coordinates. Nil when either axis is open-ended.
    public let pageBounds: PluginRegion?
    public init(source: PluginSource, target: PluginPixelTarget, layers: [PluginLayerDescriptor],
                hasSelection: Bool = false, selectionBounds: PluginRegion? = nil,
                layerOffsets: [UUID:PluginPoint] = [:],parallaxUnitOffset: PluginPoint = PluginPoint(),
                pageBounds: PluginRegion? = nil) {
        self.source=source; self.target=target; self.layers=layers
        self.hasSelection=hasSelection; self.selectionBounds=selectionBounds
        self.layerOffsets=layerOffsets; self.parallaxUnitOffset=parallaxUnitOffset
        self.pageBounds=pageBounds
    }
}

public enum PluginGPUEdit: Sendable {
    case createRasterLayer(id: UUID, properties: PluginNewLayerProperties, image: PluginGPUImage)
    case createFolder(id: UUID, properties: PluginNewLayerProperties)
    case writePixels(layerID: UUID, target: PluginPixelTarget, image: PluginGPUImage, blend: PluginPixelBlend)
    case layer(PluginEdit)
}
public struct PluginGPUResult: Sendable {
    public let source: PluginSource
    public let label: String
    public let edits: [PluginGPUEdit]
    public init(source: PluginSource, label: String, edits: [PluginGPUEdit]) {
        self.source=source; self.label=label; self.edits=edits
    }
}

/// Implementations may use arbitrary Metal kernels, MPS or Core ML adapters.
/// Input and result pixels stay on the GPU; CPU transfer is explicit on context.
public protocol NativeGPUImagePlugin: Sendable {
    var descriptor: PluginDescriptor { get }
    func process(_ input: PluginGPUInput, context: PluginGPUContext, progress: @escaping PluginProgress) async throws -> PluginGPUResult
}

public struct PluginCPUBuffer: Sendable {
    public let region: PluginRegion
    public let format: PluginGPUFormat
    public let bytes: Data
    /// Rows are tightly packed in the buffer's declared pixel format.
    public var bytesPerRow: Int { region.width * format.bytesPerPixel }
    public init(region: PluginRegion, format: PluginGPUFormat, bytes: Data) throws {
        let (pixels,overflow)=region.width.multipliedReportingOverflow(by:region.height)
        guard !overflow, pixels <= PluginImage.maximumByteCount/format.bytesPerPixel,
              bytes.count == pixels*format.bytesPerPixel else { throw PluginError.imageTooLarge }
        self.region=region; self.format=format; self.bytes=bytes
    }
}

/// An optional lightweight stage. Its image is displayed for review and
/// cannot produce document edits. Generation uses NativeGPUImagePlugin.
public protocol NativeGPUPreviewPlugin: Sendable {
    func preview(_ input: PluginGPUInput, context: PluginGPUContext,
                 progress: @escaping PluginProgress) async throws -> PluginGPUImage
}
