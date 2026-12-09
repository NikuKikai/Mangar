import Foundation
import MangarPluginSDK
import MangarImagePrimitives

nonisolated struct PreparedPluginTile: Sendable {
    let x: Int
    let y: Int
    let encodedPixels: Data
}

nonisolated enum PreparedPluginEdit: Sendable {
    case image(name: String, tiles: [PreparedPluginTile])
    case layer(PluginEdit)
}

/// Commit preparation only. Preview never tiles, compresses or writes history.
nonisolated enum PluginPixelPreparation {
    static func previewImage(_ result: PluginResult, input: PluginInput, coverage: [UInt8]?) throws -> PluginImage? {
        try validate(result,input:input,coverage:coverage)
        for edit in result.edits {
            guard case .createRasterLayer(_,let image,_,_) = edit else { continue }
            try Task.checkCancellation()
            if let coverage {
                var output = [UInt8](repeating:0,count:image.rgba.count)
                let status = image.rgba.withUnsafeBufferPointer { source in
                    coverage.withUnsafeBufferPointer { mask in
                        output.withUnsafeMutableBufferPointer { target in
                            mangar_copy_rgba_row(source.baseAddress!,mask.baseAddress!,target.baseAddress!,coverage.count)
                        }
                    }
                }
                guard status >= 0 else { throw PluginError.invalidImage }
                return try PluginImage(width:image.width,height:image.height,rgba:output)
            }
            let valid = image.rgba.withUnsafeBufferPointer { mangar_validate_rgba($0.baseAddress!,image.width*image.height) }
            guard valid != 0 else { throw PluginError.invalidImage }
            return image
        }
        return nil
    }

    static func validate(_ result: PluginResult, input: PluginInput, coverage: [UInt8]?) throws {
        guard result.source == input.source, !result.edits.isEmpty, result.edits.count <= 128,
              result.label.count <= 256 else { throw PluginError.invalidParameter }
        var total = 0
        for edit in result.edits {
            guard case .createRasterLayer(let name,let image,let ox,let oy) = edit else { continue }
            total += image.rgba.count
            guard total <= PluginImage.maximumByteCount, !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  name.count <= 256, (-1_000_000_000...1_000_000_000).contains(ox),
                  (-1_000_000_000...1_000_000_000).contains(oy) else { throw PluginError.invalidParameter }
            if let coverage {
                guard image.width == input.image.width, image.height == input.image.height,
                      ox == input.originX, oy == input.originY, coverage.count == image.width*image.height else { throw PluginError.invalidParameter }
            }
        }
    }

    static func prepare(_ result: PluginResult, input: PluginInput, coverage: [UInt8]?,
                        tileByteBudget: Int = 128 * 1024 * 1024) throws -> [PreparedPluginEdit] {
        try validate(result,input:input,coverage:coverage)
        var tileBytes = 0
        return try result.edits.map { edit in
            try Task.checkCancellation()
            guard case .createRasterLayer(let name,let image,let ox,let oy) = edit else { return .layer(edit) }
            let tx0 = Int(floor(Double(ox)/256)), ty0 = Int(floor(Double(oy)/256))
            let tx1 = Int(floor(Double(ox+image.width-1)/256)), ty1 = Int(floor(Double(oy+image.height-1)/256))
            var prepared: [PreparedPluginTile] = []
            try image.rgba.withUnsafeBufferPointer { source in
                try coverage.withUnsafeOptionalBytes { mask in
                    for ty in ty0...ty1 { for tx in tx0...tx1 {
                        try Task.checkCancellation()
                        var tile = Data(count:256*256*4)
                        let x0=max(ox,tx*256), x1=min(ox+image.width,(tx+1)*256)
                        let y0=max(oy,ty*256), y1=min(oy+image.height,(ty+1)*256)
                        let occupied = try tile.withUnsafeMutableBytes { raw -> Bool in
                            let destination = raw.bindMemory(to:UInt8.self).baseAddress!
                            var occupied = false
                            for y in y0..<y1 {
                                let index = (y-oy)*image.width+x0-ox
                                let status = mangar_copy_rgba_row(source.baseAddress!.advanced(by:index*4),
                                    mask?.advanced(by:index),destination.advanced(by:((y-ty*256)*256+x0-tx*256)*4),x1-x0)
                                guard status >= 0 else { throw PluginError.invalidImage }
                                occupied = occupied || status != 0
                            }
                            return occupied
                        }
                        if occupied {
                            tileBytes += tile.count
                            guard tileBytes <= tileByteBudget else { throw PluginError.imageTooLarge }
                            prepared.append(PreparedPluginTile(x:tx,y:ty,encodedPixels:try TileCodec.encode(tile)))
                        }
                    } }
                }
            }
            return .image(name:name,tiles:prepared)
        }
    }
}

nonisolated extension Optional where Wrapped == [UInt8] {
    func withUnsafeOptionalBytes<T>(_ body: (UnsafePointer<UInt8>?) throws -> T) rethrows -> T {
        if let value = self { return try value.withUnsafeBufferPointer { try body($0.baseAddress) } }
        return try body(nil)
    }
}
