import Foundation
import XCTest
import MangarPluginSDK
import GrayscalePlugin

final class GrayscalePluginTests: XCTestCase {
    private func input(_ rgba: [UInt8] = [255, 0, 0, 255]) throws -> PluginInput {
        PluginInput(source: PluginSource(sessionID: UUID(), projectID: UUID(), pageID: UUID(), layerID: UUID(), revision: 42),
                    image: try PluginImage(width: rgba.count / 4, height: 1, rgba: rgba),
                    originX: -256, originY: 512)
    }

    private func output(_ result: PluginResult) throws -> PluginImage {
        guard result.edits.count == 1,
              case .createRasterLayer(_, let image, _, _) = result.edits[0] else {
            throw PluginError.invalidImage
        }
        return image
    }

    func testGrayscaleRetainsAlphaAndDoesNotMutateInput() async throws {
        let request = try input([255, 0, 0, 255, 0, 128, 0, 128, 0, 0, 0, 0])
        let original = request.image
        let result = try await GrayscalePlugin().process(request) { _ in }
        XCTAssertEqual(try output(result).rgba, [54, 54, 54, 255, 92, 92, 92, 128, 0, 0, 0, 0])
        XCTAssertEqual(request.image, original)
        XCTAssertEqual(result.source, request.source)
        guard case .createRasterLayer(_, _, let x, let y) = result.edits[0] else { return XCTFail() }
        XCTAssertEqual(x, -256)
        XCTAssertEqual(y, 512)
    }

    func testStrengthAndDeterministicResult() async throws {
        let request = try input()
        let identity = try await GrayscalePlugin(strength: 0).process(request) { _ in }
        XCTAssertEqual(try output(identity), request.image)
        let plugin = try GrayscalePlugin(strength: 0.5)
        let first = try await plugin.process(request) { _ in }
        let second = try await plugin.process(request) { _ in }
        XCTAssertEqual(first.edits, second.edits)
        XCTAssertEqual(try output(first).rgba, [155, 27, 27, 255])
    }

    func testInvalidInputRejected() {
        XCTAssertThrowsError(try PluginImage(width: 0, height: 1, rgba: []))
        XCTAssertThrowsError(try PluginImage(width: Int.max, height: 2, rgba: []))
        XCTAssertThrowsError(try PluginImage(width: 1, height: 1, rgba: [0]))
        XCTAssertThrowsError(try PluginImage(width: 8192, height: 8192, rgba: []))
        for strength in [-1.0, 1.1, .nan, .infinity] {
            XCTAssertThrowsError(try GrayscalePlugin(strength: strength))
        }
    }

    func testProgressCompletesMonotonically() async throws {
        let progress = ProgressRecorder()
        _ = try await GrayscalePlugin().process(input()) { await progress.append($0) }
        let values = await progress.values
        XCTAssertEqual(values.first, 0)
        XCTAssertEqual(values.last, 1)
        XCTAssertEqual(values, values.sorted())
    }

    func testCancellationDuringProcessingReturnsNoResult() async throws {
        let request = PluginInput(source: try input().source,
            image: try PluginImage(width: 1, height: 128, rgba: Array(repeating: 255, count: 512)))
        let gate = CancellationGate()
        let task = Task.detached {
            try await GrayscalePlugin().process(request) { value in
                if value > 0 { await gate.pause() }
            }
        }
        await gate.waitUntilPaused()
        task.cancel()
        await gate.release()
        do {
            _ = try await task.value
            XCTFail("Cancelled processing must not return edits")
        } catch is CancellationError { }
    }
}

private actor ProgressRecorder {
    var values: [Double] = []
    func append(_ value: Double) { values.append(value) }
}

private actor CancellationGate {
    private var waiter: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var paused = false

    func pause() async {
        // Only the first callback pauses, so cancellation reaches the next check.
        guard !paused else { return }
        paused = true
        await withCheckedContinuation { continuation in
            releaseContinuation = continuation
            waiter?.resume()
            waiter = nil
        }
    }
    func waitUntilPaused() async {
        guard !paused else { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}
