import Foundation

public enum PluginError: Error, Equatable {
    case invalidImage
    case imageTooLarge
    case invalidParameter
}

/// Packed rows, RGBA8, premultiplied alpha, sRGB-encoded components.
/// This initial whole-image adapter is limited to 64 MiB per image. A future
/// region/tile adapter can share the plugin lifecycle without this allocation.
public struct PluginImage: Sendable, Equatable {
    public static let maximumByteCount = 64 * 1024 * 1024
    public let width: Int
    public let height: Int
    public let rgba: [UInt8]

    public init(width: Int, height: Int, rgba: [UInt8]) throws {
        guard width > 0, height > 0 else { throw PluginError.invalidImage }
        let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        let (bytes, byteOverflow) = pixels.multipliedReportingOverflow(by: 4)
        guard !pixelOverflow, !byteOverflow else { throw PluginError.invalidImage }
        guard bytes <= Self.maximumByteCount else { throw PluginError.imageTooLarge }
        guard rgba.count == bytes else { throw PluginError.invalidImage }
        self.width = width
        self.height = height
        self.rgba = rgba
    }
}

/// Host captures these identities and revision with the input pixels. Reusing
/// this exact token is required; commit must reject a stale document revision.
public struct PluginSource: Sendable, Equatable {
    public let sessionID: UUID
    public let projectID: UUID
    public let pageID: UUID
    public let layerID: UUID
    public let revision: UInt64

    public init(sessionID: UUID, projectID: UUID, pageID: UUID, layerID: UUID, revision: UInt64) {
        self.sessionID = sessionID
        self.projectID = projectID
        self.pageID = pageID
        self.layerID = layerID
        self.revision = revision
    }
}

public struct PluginInput: Sendable {
    public let source: PluginSource
    public let image: PluginImage
    /// Integer origin in source layer-local pixels, including negative origins.
    public let originX: Int
    public let originY: Int

    public init(source: PluginSource, image: PluginImage, originX: Int = 0, originY: Int = 0) {
        self.source = source
        self.image = image
        self.originX = originX
        self.originY = originY
    }
}

public struct PluginDescriptor: Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let apiVersion: Int

    public init(id: String, name: String, version: String, apiVersion: Int = 1) {
        self.id = id
        self.name = name
        self.version = version
        self.apiVersion = apiVersion
    }
}

/// A proposal, not permission to mutate the document. The host allocates the
/// layer ID, validates placement/locks, and records pixels in its own history.
public enum PluginEdit: Sendable, Equatable {
    case createRasterLayer(name: String, image: PluginImage, originX: Int, originY: Int)
    case renameLayer(id: UUID, name: String)
    case setLayerOpacity(id: UUID, opacity: Double)
    case setLayerVisibility(id: UUID, visible: Bool)
    case removeLayer(id: UUID)
}

public struct PluginResult: Sendable {
    public let source: PluginSource
    public let label: String
    public let edits: [PluginEdit]

    public init(source: PluginSource, label: String, edits: [PluginEdit]) {
        self.source = source
        self.label = label
        self.edits = edits
    }
}

public typealias PluginProgress = @Sendable (Double) async -> Void

/// Explicit CPU/network adapter. NativeGPUImagePlugin is the editor's primary
/// interface; this adapter deliberately incurs pixel export/import costs.
public protocol NativeCPUImagePlugin: Sendable {
    var descriptor: PluginDescriptor { get }
    func process(_ input: PluginInput, progress: @escaping PluginProgress) async throws -> PluginResult
}

/// Compatibility name for the original CPU adapter.
public typealias NativeImagePlugin = NativeCPUImagePlugin
