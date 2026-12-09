import Foundation
import MangarPluginSDK
import GrayscalePlugin

/// Compares the original scalar implementation with the production GPU plugin.
/// Fixture creation and correctness checks are outside timed regions.
@main
struct PluginBenchmark {
    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let parts = start.duration(to:.now).components
        return Double(parts.seconds)*1000+Double(parts.attoseconds)/1e15
    }

    static func scalar(_ image: PluginImage, strength: Double) -> [UInt8] {
        var output = image.rgba
        for y in 0..<image.height { for x in 0..<image.width {
            let i = (y*image.width+x)*4
            let gray = 0.2126*Double(output[i])+0.7152*Double(output[i+1])+0.0722*Double(output[i+2])
            for c in 0..<3 {
                output[i+c] = UInt8(clamping:Int((Double(output[i+c])*(1-strength)+gray*strength).rounded()))
            }
        } }
        return output
    }

    static func main() async throws {
        let size = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 2048
        guard (1...4096).contains(size) else { throw PluginError.invalidParameter }
        var pixels = [UInt8](repeating:255,count:size*size*4)
        for i in 0..<size*size {
            pixels[i*4] = UInt8((i*31)&255)
            pixels[i*4+1] = UInt8(((i/size)*17)&255)
            pixels[i*4+2] = UInt8((i*13)&255)
        }
        let image = try PluginImage(width:size,height:size,rgba:pixels)
        let input = PluginInput(source:PluginSource(sessionID:UUID(),projectID:UUID(),pageID:UUID(),layerID:UUID(),revision:0),image:image)
        let plugin = try GrayscalePlugin(strength:0.8)
        let cpuStart = ContinuousClock.now
        let reference = scalar(image,strength:0.8)
        let cpu = milliseconds(since:cpuStart)
        let coldStart = ContinuousClock.now
        _ = try await plugin.process(input) { _ in }
        let cold = milliseconds(since:coldStart)
        let warmStart = ContinuousClock.now
        let result = try await plugin.process(input) { _ in }
        let warm = milliseconds(since:warmStart)
        guard case .createRasterLayer(_,let output,_,_) = result.edits[0] else { throw PluginError.invalidImage }
        var maxError = 0
        for i in reference.indices {
            let error = abs(Int(reference[i])-Int(output.rgba[i]))
            if i%4 == 3, error != 0 { throw PluginError.invalidImage }
            maxError = max(maxError,error)
        }
        guard maxError <= 1 else { throw PluginError.invalidImage }
        let report: [String:Any] = ["width":size,"height":size,"scalar_ms":cpu,
            "gpu_cold_ms":cold,"gpu_warm_ms":warm,"max_channel_error":maxError]
        print(String(decoding:try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self))
    }
}
