import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import MangarPluginSDK
import GrayscalePlugin

@main
struct PluginDemo {
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "/tmp/mangar-plugin-demo",
                            isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let colors: [[UInt8]] = [
            [255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255],
            [255, 200, 60, 255], [100, 30, 90, 128], [0, 0, 0, 0]
        ]
        let width = 384, height = 192
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for _ in 0..<height {
            for x in 0..<width { bytes.append(contentsOf: colors[x / 64]) }
        }
        let source = PluginSource(sessionID: UUID(), projectID: UUID(), pageID: UUID(), layerID: UUID(), revision: 1)
        let input = PluginInput(source: source,
                                image: try PluginImage(width: width, height: height, rgba: bytes))
        let plugin = try GrayscalePlugin()
        let task = Task.detached { try await plugin.process(input) { _ in } }
        let result = try await task.value
        guard case .createRasterLayer(_, let image, _, _) = result.edits.first else {
            throw PluginError.invalidImage
        }
        try writePNG(input.image, to: directory.appendingPathComponent("input.png"))
        try writePNG(image, to: directory.appendingPathComponent("grayscale.png"))
        print("Processed with \(plugin.descriptor.id)")
        print("Input: \(directory.appendingPathComponent("input.png").path)")
        print("Result: \(directory.appendingPathComponent("grayscale.png").path)")
        print("Returned \(result.edits.count) proposed edit; no document was modified.")
    }

    static func writePNG(_ image: PluginImage, to url: URL) throws {
        let data = Data(image.rgba) as CFData
        let bitmap = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            .union(.byteOrder32Big)
        guard let provider = CGDataProvider(data: data),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let cgImage = CGImage(width: image.width, height: image.height,
                                    bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: image.width * 4, space: space,
                                    bitmapInfo: bitmap, provider: provider, decode: nil,
                                    shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL,
                                                               UTType.png.identifier as CFString, 1, nil) else {
            throw PluginError.invalidImage
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { throw PluginError.invalidImage }
    }
}
