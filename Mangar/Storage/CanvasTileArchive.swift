import Foundation
import CoreGraphics

nonisolated fileprivate final class TileArchiveDirectory: @unchecked Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("MangarTiles-"+UUID().uuidString,isDirectory:true)
    deinit { try? FileManager.default.removeItem(at:url) }
}
nonisolated fileprivate final class TileArchiveFile {
    let url: URL
    // The directory outlives every shared immutable file reference.
    let directory: TileArchiveDirectory
    let byteCount: Int
    init(url: URL, directory: TileArchiveDirectory, byteCount: Int) { self.url=url; self.directory=directory; self.byteCount=byteCount }
    deinit { try? FileManager.default.removeItem(at:url) }
}

nonisolated final class CanvasArchivedTileReference: @unchecked Sendable {
    private static let historyDirectory=TileArchiveDirectory()
    fileprivate let entry: TileArchiveFile
    fileprivate init(_ entry: TileArchiveFile) { self.entry=entry }
    func encodedData() throws -> Data { try Data(contentsOf:entry.url) }
    var byteCount: Int { entry.byteCount }
    static func storing(_ data: Data) throws -> CanvasArchivedTileReference {
        let directory=historyDirectory
        try FileManager.default.createDirectory(at:directory.url,withIntermediateDirectories:true)
        let url=directory.url.appendingPathComponent(UUID().uuidString+".tile")
        try data.write(to:url,options:.atomic)
        return CanvasArchivedTileReference(TileArchiveFile(url:url,directory:directory,byteCount:data.count))
    }
}

/// Immutable file ownership is shared by reference. A clone is metadata-only;
/// mutation creates a new file, and cannot invalidate another checkpoint.
final class CanvasTileArchive {
    private let directory = TileArchiveDirectory()
    private var entries: [TileKey:TileArchiveFile] = [:]
    private(set) var files: [TileKey:URL] = [:]
    var bounds: [TileKey:CGRect] = [:]
    init() { }
    private func destination() throws -> URL {
        try FileManager.default.createDirectory(at:directory.url,withIntermediateDirectories:true)
        return directory.url.appendingPathComponent(UUID().uuidString+".tile")
    }
    private func publish(_ file: URL, for key: TileKey) {
        let bytes=(try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
        entries[key] = TileArchiveFile(url:file,directory:directory,byteCount:bytes)
        files[key] = file
        bounds.removeValue(forKey:key)
    }
    func put(_ pixels: Data, for key: TileKey) throws {
        let file = try destination()
        try TileCodec.encode(pixels).write(to: file, options: .atomic)
        publish(file,for:key)
    }
    /// Reuse host-encoded results; validate once without recompressing them.
    @discardableResult
    func putEncoded(_ encoded: Data, for key: TileKey) throws -> Data {
        let pixels = try TileCodec.decode(encoded)
        guard pixels.count == key.rawSize else { throw TileCodec.CodecError.invalidTile }
        let file = try destination()
        try encoded.write(to:file,options:.atomic)
        publish(file,for:key)
        return pixels
    }
    func importFile(_ file: URL, for key: TileKey) throws {
        let target = try destination()
        do { try FileManager.default.linkItem(at:file,to:target) }
        catch { try FileManager.default.copyItem(at:file,to:target) }
        publish(target,for:key)
    }
    func read(_ key: TileKey) throws -> Data? { try files[key].map { try TileCodec.decode(Data(contentsOf: $0)) } }
    func reference(for key: TileKey) -> CanvasArchivedTileReference? { entries[key].map(CanvasArchivedTileReference.init) }
    func install(_ reference: CanvasArchivedTileReference, for key: TileKey) {
        entries[key]=reference.entry; files[key]=reference.entry.url
    }
    func validate() throws {
        for key in files.keys {
            guard let bytes = try read(key), bytes.count == key.rawSize else { throw TileCodec.CodecError.corruptedTile }
        }
    }
    func remove(_ key: TileKey) {
        files.removeValue(forKey:key)
        entries.removeValue(forKey:key)
        bounds.removeValue(forKey: key)
    }
    func clone() throws -> CanvasTileArchive {
        let copy = CanvasTileArchive()
        copy.entries = entries
        copy.files = files
        copy.bounds = bounds
        return copy
    }
}
