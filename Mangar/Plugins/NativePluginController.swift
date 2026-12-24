import Foundation
import Combine
import UIKit
import SwiftUI
import MangarPluginSDK
@_spi(Host) import MangarPluginUI

nonisolated struct PluginRunTimings: Sendable {
    var inputMilliseconds=0.0
    var processingMilliseconds=0.0
    var previewMilliseconds=0.0
    var preparationMilliseconds=0.0
    var commitMilliseconds=0.0
    var inputWasCached=false
    var pixelCount=0
    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let parts=start.duration(to:.now).components
        return Double(parts.seconds)*1000+Double(parts.attoseconds)/1e15
    }
}
nonisolated private enum PluginComputation: Sendable {
    case preview(PluginGPUImage, PluginGPUInput, PluginGPUContext, Double)
    case cpu(PluginResult,PluginImage?,PluginInput,[UInt8]?,Double,Double)
    case gpu(PluginGPUResult,PluginGPUInput,PluginGPUContext,Double)
}
private enum PendingPluginResult {
    case cpu(PluginResult,PluginInput,[UInt8]?)
    case gpu(PreparedGPUPluginResult,PluginGPUInput,PluginGPUContext)
}

@MainActor
final class NativePluginController: ObservableObject {
    weak var session: EditorSession?
    let registrations: [NativePluginContribution]
    @Published var isPresented=false
    @Published private var configuration: PluginConfiguration
    @Published private(set) var selectedID: String
    @Published private(set) var progress=0.0
    @Published private(set) var isRunning=false
    @Published private(set) var isCommitting=false
    @Published private(set) var timings=PluginRunTimings()
    @Published private(set) var gpuCounters=PluginGPUCounters()
    @Published private(set) var inputGPUPreview: PluginGPUImage?
    @Published private(set) var outputGPUPreview: PluginGPUImage?
    // Only explicit CPU plugins use these previews.
    @Published private(set) var inputPreview: UIImage?
    @Published private(set) var outputPreview: UIImage?
    @Published private(set) var error: String?
    private var generation=UUID()
    private var worker: Task<PluginComputation,Error>?
    private var commitWorker: Task<([PreparedPluginEdit],Double),Error>?
    private var cachedCPUInput: (PluginInput,[UInt8]?)?
    private var cachedGPUInput: (PluginGPUInput,PluginGPUContext)?
    private var runningGPUContext: PluginGPUContext?
    private var observer: Task<Void,Never>?
    private var scheduledPreview: Task<Void,Never>?
    private var pending: PendingPluginResult?

    init(session: EditorSession,registrations: [NativePluginContribution]? = nil) {
        let registrations=registrations ?? NativePluginRegistry.bundled
        precondition(!registrations.isEmpty && Set(registrations.map(\.id)).count == registrations.count)
        self.session=session; self.registrations=registrations
        self.selectedID=registrations[0].id; self.configuration=registrations[0].defaults
    }
    var registration: NativePluginContribution { registrations.first {$0.id == selectedID}! }
    var canAccept: Bool { pending != nil && !isRunning }
    func present() {
        isPresented = true
        if registration.runPolicy == .automaticPreview { runAutomaticPreview() }
    }
    func select(_ id: String) {
        guard !isCommitting, id != selectedID, let entry = registrations.first(where: { $0.id == id }) else { return }
        cancel()
        selectedID = id
        configuration = entry.defaults
        if isPresented, entry.runPolicy == .automaticPreview { runAutomaticPreview() }
    }
    func settingsView() -> AnyView {
        let entry = registration
        return entry.makeSettings(configurationBinding(for: entry.id, defaults: entry.defaults))
    }

    func configurationBinding(for id: String, defaults: PluginConfiguration) -> Binding<PluginConfiguration> {
        Binding(
            get: { self.selectedID == id ? self.configuration : defaults },
            set: { value in
                guard self.selectedID == id, !self.isCommitting, self.configuration != value else { return }
                self.configuration = value
                self.configurationChanged()
            }
        )
    }
    private func configurationChanged() {
        cancel(keepingInput: true)
        guard isPresented, registration.runPolicy == .automaticPreview else { return }
        scheduledPreview=Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            guard let self, self.isPresented, !Task.isCancelled else { return }
            self.scheduledPreview=nil; self.runAutomaticPreview()
        }
    }
    func cancel(keepingInput: Bool = false) {
        generation=UUID()
        scheduledPreview?.cancel(); scheduledPreview=nil
        runningGPUContext?.cancel(); runningGPUContext=nil
        worker?.cancel(); commitWorker?.cancel(); observer?.cancel()
        worker=nil; commitWorker=nil; observer=nil; pending=nil
        isRunning=false; isCommitting=false; progress=0; error=nil
        outputPreview=nil; outputGPUPreview=nil
        if !keepingInput { inputPreview=nil; inputGPUPreview=nil; cachedCPUInput=nil; cachedGPUInput=nil }
    }
    func close() { cancel(); isPresented=false }

    func previewFailed(_ image: PluginGPUImage,_ failure: Error) {
        guard isPresented, inputGPUPreview === image || outputGPUPreview === image else { return }
        cancel()
        error=Self.errorMessage(failure)
    }

    func run() { start(previewOnly: false) }

    func runPreview() {
        guard registration.hasDedicatedPreview else { return }
        start(previewOnly: true)
    }

    private func runAutomaticPreview() {
        start(previewOnly: registration.hasDedicatedPreview)
    }

    private func start(previewOnly: Bool) {
        guard isPresented, !isRunning, let session else { return }
        cancel(keepingInput:true)
        timings=PluginRunTimings(); gpuCounters=PluginGPUCounters()
        let token=generation
        let sink: PluginProgress = { [weak self] value in await self?.updateProgress(value,generation:token) }
        do {
            let task: Task<PluginComputation,Error>
            let execution = try registration.makeExecution(configuration: configuration, previewOnly: previewOnly)
            switch execution {
            case .gpu, .preview:
                if case .gpu(let plugin) = execution {
                    guard plugin.descriptor.id == selectedID, plugin.descriptor.apiVersion == 2 else { throw EditorMutationError.unavailable }
                }
                let started=ContinuousClock.now
                let input: PluginGPUInput, context: PluginGPUContext
                if let cached=cachedGPUInput, (try? session.validateGPUPluginSource(cached.0.source,target:cached.0.target)) != nil {
                    input=cached.0; context=try cached.1.fork(); timings.inputWasCached=true
                } else { (input,context)=try session.prepareGPUPluginInvocation(); inputGPUPreview=nil }
                cachedGPUInput=(input,context); runningGPUContext=context
                inputPreview=nil
                timings.inputMilliseconds=PluginRunTimings.milliseconds(since:started)
                context.setPreviewObserver { [weak self] image in await self?.showGPUInput(image,generation:token) }
                task=Task.detached(priority:.userInitiated) {
                    let start=ContinuousClock.now
                    switch execution {
                    case .gpu(let plugin):
                        let result = try await plugin.process(input, context: context, progress: sink)
                        try context.checkCancellation()
                        return .gpu(result, input, context, PluginRunTimings.milliseconds(since: start))
                    case .preview(let plugin):
                        let image = try await plugin.preview(input, context: context, progress: sink)
                        try context.validate(image)
                        try await context.waitForGPU()
                        return .preview(image, input, context, PluginRunTimings.milliseconds(since: start))
                    case .cpu:
                        throw EditorMutationError.unavailable
                    }
                }
            case .cpu(let plugin):
                guard plugin.descriptor.id == selectedID, (1...2).contains(plugin.descriptor.apiVersion) else { throw EditorMutationError.unavailable }
                let started=ContinuousClock.now
                let input: PluginInput, coverage: [UInt8]?
                if let cached=cachedCPUInput, (try? session.validatePluginSource(cached.0.source)) != nil {
                    (input,coverage)=cached; timings.inputWasCached=true
                } else {
                    (input,coverage)=try session.preparePluginInput()
                    cachedCPUInput=(input,coverage); inputPreview=try Self.preview(input.image)
                }
                inputGPUPreview=nil
                timings.inputMilliseconds=PluginRunTimings.milliseconds(since:started)
                timings.pixelCount=input.image.width*input.image.height
                task=Task.detached(priority:.userInitiated) {
                    let start=ContinuousClock.now
                    let result=try await plugin.process(input,progress:sink)
                    try Task.checkCancellation()
                    let process=PluginRunTimings.milliseconds(since:start), previewStart=ContinuousClock.now
                    let preview=try PluginPixelPreparation.previewImage(result,input:input,coverage:coverage)
                    return .cpu(result,preview,input,coverage,process,PluginRunTimings.milliseconds(since:previewStart))
                }
            }
            isRunning=true; worker=task
            observer=Task { [weak self] in
                do {
                    let computed=try await task.value
                    guard let self, self.generation == token, let session=self.session else { return }
                    try Task.checkCancellation()
                    switch computed {
                    case .preview(let image, let input, let context, let milliseconds):
                        try session.validateGPUPluginSource(input.source, target: input.target)
                        self.outputGPUPreview = image
                        self.timings.processingMilliseconds = milliseconds
                        self.gpuCounters = context.counters
                    case .gpu(let result,let input,let context,let milliseconds):
                        let started=ContinuousClock.now
                        let ready=try await session.prepareGPUPluginResult(result,input:input,context:context)
                        guard self.generation == token else { return }
                        try context.checkCancellation()
                        self.pending = .gpu(ready,input,context)
                        self.outputGPUPreview=ready.preview ?? self.inputGPUPreview
                        self.outputPreview=nil
                        self.timings.processingMilliseconds=milliseconds
                        self.timings.previewMilliseconds=PluginRunTimings.milliseconds(since:started)
                        self.gpuCounters=context.counters
                    case .cpu(let result,let preview,let input,let coverage,let process,let previewTime):
                        try session.validatePluginSource(result.source)
                        self.pending = .cpu(result,input,coverage)
                        self.outputPreview=try preview.map { try Self.preview($0) }
                        self.timings.processingMilliseconds=process; self.timings.previewMilliseconds=previewTime
                    }
                    self.isRunning=false; self.progress=1; self.worker=nil; self.observer=nil
                } catch {
                    guard let self, self.generation == token else { return }
                    self.fail(error)
                }
            }
        } catch { inputPreview=nil; inputGPUPreview=nil; fail(error) }
    }

    func accept() {
        guard canAccept, let pending, let session else { return }
        switch pending {
        case .gpu(let prepared,let input,let context):
            do {
                try context.checkCancellation()
                let start=ContinuousClock.now
                let accepted=try session.commitGPUPluginResult(prepared,input:input)
                timings.commitMilliseconds=PluginRunTimings.milliseconds(since:start)
                gpuCounters=context.counters
                if accepted { close() } else { error=session.message }
            } catch { self.error=Self.errorMessage(error) }
        case .cpu(let result,let input,let coverage):
            do { try session.validatePluginSource(result.source) }
            catch { self.error=Self.errorMessage(error); return }
            let token=generation
            isRunning=true; isCommitting=true; progress=0
            let task=Task.detached(priority:.userInitiated) {
                let start=ContinuousClock.now
                let prepared=try PluginPixelPreparation.prepare(result,input:input,coverage:coverage)
                try Task.checkCancellation()
                return (prepared,PluginRunTimings.milliseconds(since:start))
            }
            commitWorker=task
            observer=Task { [weak self] in
                do {
                    let (prepared,milliseconds)=try await task.value
                    guard let self, self.generation == token, let session=self.session else { return }
                    try Task.checkCancellation()
                    self.timings.preparationMilliseconds=milliseconds
                    let start=ContinuousClock.now
                    let accepted=try session.commitPluginResult(result,prepared:prepared)
                    self.timings.commitMilliseconds=PluginRunTimings.milliseconds(since:start)
                    if accepted { self.close() }
                    else { self.fail(EditorMutationError.invalidOperation) }
                } catch {
                    guard let self, self.generation == token else { return }
                    self.fail(error)
                }
            }
        }
    }
    private func showGPUInput(_ image: PluginGPUImage,generation token: UUID) {
        guard generation == token else { return }
        inputGPUPreview=image; inputPreview=nil
        timings.pixelCount=image.region.width*image.region.height
    }
    private func fail(_ failure: Error) {
        isRunning=false; isCommitting=false; pending=nil; worker=nil; commitWorker=nil; observer=nil
        if !(failure is CancellationError) { error=Self.errorMessage(failure) }
    }
    private func updateProgress(_ value: Double,generation token: UUID) {
        guard generation == token, value.isFinite else { return }
        progress=max(progress,min(1,max(0,value)))
    }
    private static func errorMessage(_ error: Error) -> String {
        if let value=error as? PluginGPUError {
            switch value {
            case .budgetExceeded: return EditorMutationError.budgetExceeded.localizedDescription
            case .unavailableInput: return EditorMutationError.emptyInput.localizedDescription
            default: return EditorMutationError.invalidOperation.localizedDescription
            }
        }
        if let value=error as? PluginError {
            switch value {
            case .imageTooLarge: return EditorMutationError.budgetExceeded.localizedDescription
            default: return EditorMutationError.invalidOperation.localizedDescription
            }
        }
        return error.localizedDescription
    }
    private static func preview(_ image: PluginImage) throws -> UIImage {
        let bitmap=CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue).union(.byteOrder32Big)
        guard let provider=CGDataProvider(data:Data(image.rgba) as CFData), let space=CGColorSpace(name:CGColorSpace.sRGB),
              let cg=CGImage(width:image.width,height:image.height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:image.width*4,
                space:space,bitmapInfo:bitmap,provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else { throw EditorMutationError.invalidOperation }
        return UIImage(cgImage:cg)
    }
}
