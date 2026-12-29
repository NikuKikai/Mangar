import Foundation
import Combine
import UIKit
import MangarPluginSDK

@MainActor
final class EditorSession: ObservableObject {
    @Published private(set) var page: PageRecord
    @Published private(set) var manifest: ProjectManifest
    @Published private(set) var selectedLayerIDs: [UUID]
    @Published private(set) var selectedEditTarget: LayerEditTarget = .content
    @Published var brush = AppToolPreferences.loadBrush() {
        didSet {
            if brush != oldValue {
                AppToolPreferences.saveBrush(brush)
                scheduleBrushResourceSave()
            }
        }
    }
    @Published private(set) var brushResources: [BrushResource] = []
    private var resourceSaveTask: Task<Void, Never>?
    @Published var pressureCurve = AppToolPreferences.loadPressureCurve() {
        didSet {
            if pressureCurve != oldValue { AppToolPreferences.savePressureCurve(pressureCurve) }
        }
    }
    @Published var usesTransparentColor = AppToolPreferences.loadTransparentColor() {
        didSet { AppToolPreferences.saveTransparentColor(usesTransparentColor) }
    }
    @Published private(set) var colorPresets = AppToolPreferences.loadColorPresets()
    @Published var showsTargetTint = false
    @Published var showsSelectionTint = false
    @Published private(set) var isFilling = false
    @Published var bucketSettings = BucketSettings.load() {
        didSet { bucketSettings.save() }
    }
    @Published var selectedTool: DrawingTool = .brush
    @Published var activeModifiers: Set<EditorModifier> = []
    @Published var freeTransform: FreeTransformState?
    @Published var editingGuideID: UUID?
    @Published var isEditingGuideOnCanvas = false
    @Published private(set) var hasClipboard = false
    private var clipboard: MetalCanvasRenderer.LayerClipboard?
    private var guideSnapper = DrawingGuideSnapper()
    private var strokeStabilizer = StrokeStabilizer()
    private var lastRawStrokePoint: CGPoint?
    @Published var message: String?
    @Published var exportURL: URL?
    @Published private(set) var viewportRevision = 0
    @Published private(set) var contentRevision = 0
    @Published var showsRulers = UserDefaults.standard.bool(forKey:"MangarShowsRulers") {
        didSet { UserDefaults.standard.set(showsRulers,forKey:"MangarShowsRulers") }
    }
    @Published private(set) var historyRevision = 0
    @Published private(set) var needsSave = false
    @Published private(set) var pageThumbnails: [UUID: UIImage] = [:]

    @Published var showsFacingPage = UserDefaults.standard.object(forKey: "MangarShowsFacingPage") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showsFacingPage,forKey: "MangarShowsFacingPage")
            renderer.showsFacingPage = showsFacingPage
        }
    }
    @Published var facingPageOpacity = UserDefaults.standard.object(forKey: "MangarFacingPageOpacity") as? Double ?? 1 {
        didSet {
            UserDefaults.standard.set(facingPageOpacity,forKey: "MangarFacingPageOpacity")
            renderer.facingPageOpacity = facingPageOpacity
        }
    }
    var supportsParallax:Bool { manifest.purpose == .unrestricted && page.pageSurface.kind == .normal }
    var selectedParallaxEnabled:Bool { !selectedLayers.isEmpty && selectedLayers.allSatisfy(\.isParallaxEnabled) }
    var selectedEffectiveZ:Int { selectedLayer.map { $0.isParallaxEnabled ? $0.z : 0 } ?? 0 }
    func changeSelectedParallax(on:Bool,z value:Double) {
        let z=min(99,max(-99,Int(value.rounded())))
        if layerPropertyOriginal != nil {
            previewLayerProperties { $0.isParallaxEnabled=on;$0.z=z }
        } else {
            guard !selectedLayerIDs.isEmpty else { return }
            endStroke()
            var layers=page.layers
            for index in layers.indices where selectedLayerIDs.contains(layers[index].id) {
                layers[index].isParallaxEnabled=on
            }
            if layers != page.layers { perform(.replaceLayerStack(layers)) }
        }
    }
    func previewLayerZ(_ value:Double) {
        let z=min(99,max(-99,Int(value.rounded())))
        previewLayerProperties { $0.z=z }
    }

    var facingPagePair: FacingPagePair? { FacingPagePair.resolve(manifest: manifest,page: page) }
    var bookPageReferenceRequest: BookPageReferenceRequest? {
        BookPreviewLayout(manifest:manifest).references(manifest:manifest,page:page)
    }
    @Published private(set) var referencesLoading = false
    @Published var showsReversePage = UserDefaults.standard.object(forKey:"MangarShowsReversePage") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsReversePage,forKey:"MangarShowsReversePage");renderer.showsReversePage=showsReversePage }
    }
    @Published var showsReversePageMask = UserDefaults.standard.bool(forKey:"MangarShowsReversePageMask") {
        didSet { UserDefaults.standard.set(showsReversePageMask,forKey:"MangarShowsReversePageMask");renderer.showsReversePageMask=showsReversePageMask }
    }
    var hasReversePage: Bool { !(bookPageReferenceRequest?.reverses.isEmpty ?? true) }
    private var loadedReferences: BookPageReferenceRequest?
    private var referenceTask: Task<Void,Never>?
    private var referenceViewActive = true

    func setReferenceViewActive(_ active: Bool) {
        referenceViewActive=active
        if active { refreshBookPageReferences() }
        else {
            referenceTask?.cancel(); referenceTask=nil;loadedReferences=nil
            referencesLoading=false;renderer.clearPageReferences()
        }
    }
    func refreshBookPageReferences() {
        guard referenceViewActive else { return }
        let request=bookPageReferenceRequest
        guard request != loadedReferences else { return }
        referenceTask?.cancel();loadedReferences=request;renderer.clearPageReferences()
        guard let request else { referencesLoading=false;return }
        referencesLoading=true
        referenceTask=Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { referencesLoading=false } }
            do {
                // References only address other pages; avoid snapshotting the
                // active GPU document or interrupting a stroke during loading.
                let source=DocumentPreviewSource(manifest:manifest,currentPage:page,store:store)
                if let pair=request.facing {
                    await Task.yield();try Task.checkCancellation()
                    let partner=try source.pageRecord(for:pair.partnerID)
                    let texture=try source.texture(for:pair.partnerID,region:.canvas,maxDimension:4096)
                    renderer.setFacingPageTexture(ownerID:request.ownerID,
                        rect:pair.destinationRect(current:page,partner:partner),texture:texture)
                }
                var images:[PageReferenceTexture]=[]
                let rect=page.contentRect
                for pair in request.reverses {
                    await Task.yield();try Task.checkCancellation()
                    guard let id=pair.reverse.source else { continue }
                    let texture=try source.texture(for:id,maxDimension:4096)
                    let area=CGRect(x:rect.minX+rect.width*Double(pair.front.u0),y:rect.minY,
                        width:rect.width*Double(pair.front.u1-pair.front.u0),height:rect.height)
                    images.append(PageReferenceTexture(rect:area,texture:texture,uv:SIMD2(pair.reverse.u1,pair.reverse.u0)))
                }
                try Task.checkCancellation()
                guard page.id == request.ownerID else { return }
                renderer.setReversePageTextures(ownerID:request.ownerID,images:images)
            } catch is CancellationError { } catch {
                loadedReferences=nil;message=error.localizedDescription
            }
        }
    }
    func selectReversePage() {
        guard hasReversePage,!referencesLoading else { return }
        do { changeSelection(try renderer.reversePageSelection()) }
        catch { message=error.localizedDescription }
    }

    let renderer: MetalCanvasRenderer
    private let store: ProjectStore

    func makeDocumentPreviewSource() throws -> DocumentPreviewSource {
        endStroke()
        endLayerPropertyEdit()
        releaseModifiers()
        let archive = needsSave || !renderer.dirtyTileKeys.isEmpty ? try renderer.checkpointArchive() : nil
        return DocumentPreviewSource(manifest: manifest, currentPage: page,
            currentArchive: archive, store: store)
    }
    private let pluginSessionID = UUID()
    private let pluginProjectID = UUID()
    lazy var plugins = NativePluginController(session:self)
    private var history: CommandHistory
    private let inkClock = ContinuousInkClock()
    private var strokeStartTime: TimeInterval = 0
    private var activeStroke: StrokeCommand?
    private var activeMirrorStroke: StrokeCommand?
    private var activeSymmetryGuide: DrawingGuide?
    private var regionTool: DrawingTool?
    private var selectionPath: [SelectionPoint] = []
    private var regionBrush: BrushConfiguration?
    private var regionErases = false
    private var regionTarget: LayerEditTarget = .content
    private var regionLayerID: UUID?
    private var selectionStart: CGPoint?
    private var selectionMode: SelectionCombineMode = .replace
    private var layerPropertyOriginal: [LayerRecord]?
    private var layerPropertyTargets: Set<UUID> = []

    init(projectURL: URL) throws {
        let store = ProjectStore(root: projectURL)
        let (manifest, initialPage, initialTiles) = try store.loadIndex()
        let renderer = try MetalCanvasRenderer(page: initialPage,supportsParallax:manifest.purpose == .unrestricted)
        try renderer.restore(initialTiles)
        self.store = store
        self.page = initialPage
        self.manifest = manifest
        self.renderer = renderer
        self.selectedLayerIDs = initialPage.layers.last.map { [$0.id] } ?? []
        self.history = CommandHistory(checkpoint: DocumentCheckpoint(page: initialPage,
                                                                      archive: initialTiles))
        renderer.showsFacingPage = showsFacingPage
        renderer.facingPageOpacity = facingPageOpacity
        renderer.showsReversePage = showsReversePage
        renderer.showsReversePageMask = showsReversePageMask
        renderer.onViewportChanged = { [weak self] in self?.viewportRevision += 1 }
        renderer.onContentChanged = { [weak self] in self?.contentRevision += 1 }
        renderer.onStorageError = { [weak self] error in self?.message = error.localizedDescription }
        do {
            try BrushResourceStore.shared.update(brush)
            brushResources = try BrushResourceStore.shared.resources()
        } catch { message = error.localizedDescription }
    }

    var inkPreset: BrushPresetID {
        BrushPresetID.inkPresets.contains(brush.preset) ? brush.preset : AppToolPreferences.loadLastInkPreset()
    }

    var inkBrushID: String {
        if let id = brush.resourceID { return id.uuidString }
        if !BrushPresetID.inkPresets.contains(brush.preset), let id = AppToolPreferences.loadLastBrushResource(),
           brushResources.contains(where: { $0.id == id }) { return id.uuidString }
        return inkPreset.rawValue
    }
    func activateInkBrush() {
        if let id = UUID(uuidString: inkBrushID), let resource = brushResources.first(where: { $0.id == id }) {
            if brush.resourceID == id { endStroke(); cancelSelection(); selectedTool = .brush }
            else { selectBrushResource(resource) }
        } else { selectBrush(inkPreset) }
    }

    func selectBrush(_ preset: BrushPresetID) {
        endStroke()
        cancelSelection()
        flushBrushResource()
        brush.select(preset)
        selectedTool = .brush
    }

    var brushName: String {
        brushResources.first(where: { $0.id == brush.resourceID })?.name ?? brush.preset.name
    }
    private func scheduleBrushResourceSave() {
        resourceSaveTask?.cancel()
        guard brush.resourceID != nil else { return }
        let configuration = brush
        resourceSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
                guard let self else { return }
                try BrushResourceStore.shared.update(configuration)
                self.brushResources = try BrushResourceStore.shared.resources()
            } catch is CancellationError { } catch { self?.message = error.localizedDescription }
        }
    }
    func flushBrushResource() {
        resourceSaveTask?.cancel()
        do {
            try BrushResourceStore.shared.update(brush)
            brushResources = try BrushResourceStore.shared.resources()
        } catch { message = error.localizedDescription }
    }
    func selectBrushResource(_ resource: BrushResource) {
        endStroke(); cancelSelection(); flushBrushResource()
        do {
            let current = try BrushResourceStore.shared.resources().first { $0.id == resource.id }
            guard let current else { throw BrushResourceError.invalidResource }
            let configuration = try BrushResourceStore.shared.configuration(current, color: brush)
            _ = try BrushResourceStore.shared.assets(for: configuration)
            brush = configuration; selectedTool = .brush
        } catch { message = error.localizedDescription }
    }
    func copyBrushResource() {
        endStroke(); flushBrushResource()
        do {
            let resource = try BrushResourceStore.shared.create(name: brushName + L10n.text(" 副本"), configuration: brush)
            brushResources = try BrushResourceStore.shared.resources()
            brush = try BrushResourceStore.shared.configuration(resource, color: brush)
            selectedTool = .brush
        } catch { message = error.localizedDescription }
    }
    func renameBrushResource(_ name: String) {
        guard let id = brush.resourceID else { return }
        do {
            try BrushResourceStore.shared.rename(id, name: name)
            brushResources = try BrushResourceStore.shared.resources()
        } catch { message = error.localizedDescription }
    }
    func resetBrushResource() {
        endStroke(); resourceSaveTask?.cancel()
        do {
            if let id = brush.resourceID { brush = try BrushResourceStore.shared.reset(id, color: brush) }
            else {
                var defaults = MangaBrushes.configuration(brush.preset)
                defaults.red = brush.red; defaults.green = brush.green; defaults.blue = brush.blue
                brush = defaults
            }
            brushResources = try BrushResourceStore.shared.resources()
        } catch { message = error.localizedDescription }
    }
    func importBrushTips(_ urls: [URL], channel: BrushTipChannel) {
        endStroke()
        guard urls.count + brush.stampSettings.assetIDs.count <= 16 else {
            message = L10n.text("每支笔刷最多使用 16 张笔尖素材。"); return
        }
        do {
            var assets: [BrushTipAsset] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let asset = try BrushTipImporter.load(url, channel: channel)
                try BrushResourceStore.shared.store(asset); assets.append(asset)
            }
            var stamp = brush.stampSettings
            if stamp.assetIDs.isEmpty { stamp.rotation = .fixed }
            stamp.assetIDs += assets.map(\.id)
            brush.stampSettings = stamp
        } catch { message = error.localizedDescription }
    }

    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }
    var selectedLayerID: UUID? { selectedLayerIDs.first }
    var selectedLayers: [LayerRecord] {
        selectedLayerIDs.compactMap { id in page.layers.first(where: { $0.id == id }) }
    }
    var selectedLayer: LayerRecord? {
        page.layers.first(where: { $0.id == selectedLayerID })
    }
    var selectedLockActionWillLock: Bool {
        !selectedLayers.allSatisfy(\.isLocked)
    }
    var canDeleteSelection: Bool {
        if selectedEditTarget == .mask {
            return selectedLayer.map { $0.hasMask && !page.isEffectivelyLocked($0.id) } ?? false
        }
        return !selectedLayerIDs.isEmpty && selectedLayerIDs.allSatisfy(canDeleteLayer)
    }
    var pageNumber: Int {
        manifest.firstPageNumber(for: page.id)
    }

    func beginStroke(at point: CGPoint, pressure: CGFloat, timestamp: TimeInterval,
                     altitude: CGFloat, azimuth: CGFloat) {
        guard !isFilling else { return }
        if selectedTool == .bucket { fillBucket(at: point); return }
        guard !selectedTool.isRegionTool else { return }
        guard let selectedLayerID, renderer.isInsideCanvas(point),
              page.layers.contains(where: { $0.id == selectedLayerID &&
                  (selectedEditTarget == .mask ? $0.hasMask : $0.kind == .paint) }),
              page.isEffectivelyVisible(selectedLayerID),
              !page.isEffectivelyLocked(selectedLayerID) else { return }
        cancelStroke()
        strokeStartTime = timestamp
        let configuration = editingBrush.validated
        let definition = configuration.definition
        let assets: [BrushTipAsset]
        do { assets = try BrushResourceStore.shared.assets(for: configuration) }
        catch { message = error.localizedDescription; return }
        let refSpan = Double(max(page.width, page.height))
        let snapThreshold = Double(6.0 / max(renderer.zoom, 0.05))
        guideSnapper.begin(at: point, guides: page.guides, referenceSpan: refSpan, lockThreshold: snapThreshold)
        let startPoint = guideSnapper.snap(point) ?? point
        strokeStabilizer.begin(at: startPoint, amount: configuration.stabilizationValue)
        lastRawStrokePoint = startPoint
        activeStroke = StrokeCommand(canvasOffset: renderer.layerOffset(selectedLayerID), tipAssets: assets, resourceRevision: BrushRecipe(configuration).revision, definition: definition, layerID: selectedLayerID,
            samples: [sample(startPoint, pressure, time: 0, altitude: altitude, azimuth: azimuth)],
            brush: configuration, seed: UInt64.random(in: 1...UInt64.max),
            tool: usesTransparentColor ? .eraser : selectedTool, target: selectedEditTarget,
            alphaLocked: selectedEditTarget == .content && (selectedLayer?.isAlphaLocked == true))
        if let sym = page.guides.last(where: { $0.isEnabled && $0.kind == .symmetry }) {
            activeSymmetryGuide = sym
            let mPt = sym.mirroredPoint(startPoint)
            let mAz = CGFloat(sym.mirroredAzimuth(Double(azimuth)))
            activeMirrorStroke = StrokeCommand(canvasOffset: renderer.layerOffset(selectedLayerID), tipAssets: assets, resourceRevision: BrushRecipe(configuration).revision, definition: definition, layerID: selectedLayerID,
                samples: [sample(mPt, pressure, time: 0, altitude: altitude, azimuth: mAz)],
                brush: configuration, seed: activeStroke!.seed,
                tool: activeStroke!.tool, target: selectedEditTarget,
                alphaLocked: activeStroke!.alphaLocked)
        } else {
            activeSymmetryGuide = nil
            activeMirrorStroke = nil
        }
        renderer.preview(activeStroke!, mirror: activeMirrorStroke)
        if definition.timeRate > 0 {
            inkClock.onTick = { [weak self] time in self?.appendContinuousInk(at: time) }
            inkClock.start()
        }
    }

    func appendStroke(at point: CGPoint, pressure: CGFloat, timestamp: TimeInterval,
                      altitude: CGFloat, azimuth: CGFloat, renderPreview: Bool = true) {
        guard let last = activeStroke?.samples.last else { return }
        guard let snapped = guideSnapper.snap(point) else { return }
        lastRawStrokePoint = snapped
        let filtered = strokeStabilizer.filter(snapped)
        let lowerX = page.boundary.hasMinimumX ? max(0,filtered.x) : filtered.x
        let x = page.boundary.width.map { min(lowerX,CGFloat($0-1)) } ?? lowerX
        let lowerY = page.boundary.hasMinimumY ? max(0,filtered.y) : filtered.y
        let y = page.boundary.height.map { min(lowerY,CGFloat($0-1)) } ?? lowerY
        let next = sample(CGPoint(x: x, y: y), pressure,
                          time: max(last.time, timestamp - strokeStartTime), altitude: altitude, azimuth: azimuth)
        if next == last { return }
        activeStroke?.samples.append(next)
        if let sym = activeSymmetryGuide {
            let mPt = sym.mirroredPoint(CGPoint(x: x, y: y))
            let mAz = CGFloat(sym.mirroredAzimuth(Double(azimuth)))
            activeMirrorStroke?.samples.append(sample(mPt, pressure, time: next.time, altitude: altitude, azimuth: mAz))
        }
        if renderPreview { refreshStrokePreview() }
    }

    func refreshStrokePreview() {
        if let stroke = activeStroke { renderer.preview(stroke, mirror: activeMirrorStroke) }
    }

    private func appendContinuousInk(at timestamp: TimeInterval) {
        guard var next = activeStroke?.samples.last else { inkClock.stop(); return }
        next.time = max(next.time, timestamp - strokeStartTime)
        activeStroke?.samples.append(next)
        if var mLast = activeMirrorStroke?.samples.last {
            mLast.time = next.time
            activeMirrorStroke?.samples.append(mLast)
        }
        renderer.preview(activeStroke!, mirror: activeMirrorStroke)
    }

    func endStroke() {
        inkClock.stop()
        guard var stroke = activeStroke else { return }
        var mirror = activeMirrorStroke
        if let target = lastRawStrokePoint, let last = stroke.samples.last {
            let catchUp = strokeStabilizer.catchUpPoints(to: target)
            for (idx, pt) in catchUp.enumerated() {
                let t = last.time + Double(idx + 1) * 0.002
                stroke.samples.append(sample(pt, CGFloat(last.pressure), time: t,
                                             altitude: CGFloat(last.altitude), azimuth: CGFloat(last.azimuth)))
                if let sym = activeSymmetryGuide, mirror != nil {
                    let mPt = sym.mirroredPoint(pt)
                    let mAz = CGFloat(sym.mirroredAzimuth(last.azimuth))
                    mirror?.samples.append(sample(mPt, CGFloat(last.pressure), time: t,
                                                  altitude: CGFloat(last.altitude), azimuth: mAz))
                }
            }
        }
        activeStroke = nil
        activeMirrorStroke = nil
        activeSymmetryGuide = nil
        lastRawStrokePoint = nil
        strokeStabilizer.reset()
        let postAmount = stroke.brush.postSmoothingValue
        let ext = stroke.brush.extendedSettings
        let needsPost = (postAmount > 0.001 && stroke.samples.count >= 3) ||
                        ((ext.taperStart > 0.001 || ext.taperEnd > 0.001) && stroke.samples.count >= 2)
        if needsPost {
            if postAmount > 0.001, stroke.samples.count >= 3 {
                stroke.samples = StrokeStabilizer.postSmooth(stroke.samples, amount: postAmount)
                if var m = mirror, m.samples.count >= 3 {
                    m.samples = StrokeStabilizer.postSmooth(m.samples, amount: postAmount)
                    mirror = m
                }
            }
            if ext.taperStart > 0.001 || ext.taperEnd > 0.001 {
                stroke.samples = StrokeStabilizer.applyTaper(stroke.samples, start: ext.taperStart, end: ext.taperEnd, minSize: ext.taperMinSize)
                if var m = mirror {
                    m.samples = StrokeStabilizer.applyTaper(m.samples, start: ext.taperStart, end: ext.taperEnd, minSize: ext.taperMinSize)
                    mirror = m
                }
            }
            renderer.clearPreview()
        }
        if let mirror {
            if let transaction = renderer.commitSymmetryStrokes(primary: stroke, mirror: mirror) {
                let before = transaction.patches.compactMap(\.before)
                _ = perform(.gpuTransaction(transaction))
                Task { await GPUHistoryArchiver.shared.enqueue(before) }
            }
        } else {
            perform(.stroke(stroke))
        }
    }

    func cancelStroke() {
        inkClock.stop()
        activeStroke = nil
        activeMirrorStroke = nil
        activeSymmetryGuide = nil
        renderer.clearPreview()
    }

    func beginSelection(at point: CGPoint, shift: Bool, option: Bool) {
        guard freeTransform == nil, selectedTool.isRegionTool else { return }
        endStroke()
        cancelSelection()
        if selectedTool == .lassoFill {
            guard let layer = selectedLayer,
                  (selectedEditTarget == .mask ? layer.hasMask : layer.kind == .paint),
                  page.isEffectivelyVisible(layer.id), !page.isEffectivelyLocked(layer.id) else { return }
            regionLayerID = layer.id
            regionBrush = editingBrush
            regionErases = usesTransparentColor
            regionTarget = selectedEditTarget
        }
        regionTool = selectedTool
        selectionStart = point
        selectionPath = [SelectionPoint(x: point.x, y: point.y)]
        selectionMode = shift && option ? .intersect :
            shift ? .add : option ? .subtract : .replace
        if selectedTool == .selection { renderer.previewSelection(from: point, to: point) }
        else { renderer.previewLasso(selectionPath) }
    }

    func updateSelection(to point: CGPoint) { updateSelection(along: [point]) }

    func updateSelection(along points: [CGPoint]) {
        guard let selectionStart, let point = points.last else { return }
        if regionTool == .selection {
            renderer.previewSelection(from: selectionStart, to: point)
        } else {
            var changed = false
            for point in points {
                if let last = selectionPath.last,
                   hypot(point.x - last.x, point.y - last.y) * renderer.zoom < 0.75 { continue }
                selectionPath.append(SelectionPoint(x: point.x, y: point.y))
                changed = true
            }
            if changed { renderer.previewLasso(selectionPath) }
        }
    }

    func endSelection(at point: CGPoint) {
        guard let start = selectionStart, let tool = regionTool else { return }
        updateSelection(to: point)
        let path = selectionPath
        let fillBrush = regionBrush
        let fillLayerID = regionLayerID
        let fillTarget = regionTarget
        let fillErases = regionErases
        let mode = selectionMode
        cancelSelection()
        if tool != .selection {
            guard path.count >= 3 else { return }
            if tool == .lassoFill, let fillLayerID, let fillBrush,
               page.isEffectivelyVisible(fillLayerID), !page.isEffectivelyLocked(fillLayerID) {
                perform(.lassoFill(LassoFillCommand(canvasOffset: renderer.layerOffset(fillLayerID), layerID: fillLayerID, points: path, brush: fillBrush, target: fillTarget, erases: fillErases)))
            } else if tool == .lassoSelection {
                perform(.selection(.lasso(path, mode)))
            }
            return
        }
        let x0 = min(start.x, point.x)
        let y0 = min(start.y, point.y)
        let x1 = max(start.x, point.x)
        let y1 = max(start.y, point.y)
        guard x1 - x0 >= 0.5, y1 - y0 >= 0.5 else { return }
        perform(.selection(.rectangle(SelectionRect(x: x0, y: y0,
                                                     width: x1 - x0, height: y1 - y0), mode)))
    }

    func cancelSelection() {
        selectionStart = nil
        selectionPath = []
        regionTool = nil
        regionLayerID = nil
        regionBrush = nil
        renderer.clearSelectionPreview()
    }

    func changeSelection(_ command: SelectionCommand) {
        guard freeTransform == nil else { return }
        cancelStroke()
        cancelSelection()
        perform(.selection(command))
    }

    func setModifier(_ modifier: EditorModifier, pressed: Bool) {
        var modifiers = activeModifiers
        if pressed {
            modifiers.insert(modifier)
        } else {
            modifiers.remove(modifier)
        }
        activeModifiers = modifiers
    }

    func releaseModifiers() {
        activeModifiers.removeAll()
    }

    func pickColor(at point: CGPoint) {
        guard let color = renderer.sampleColor(at: point) else { return }
        usesTransparentColor = false
        brush.red = Double(color.x)
        brush.green = Double(color.y)
        brush.blue = Double(color.z)
    }

    func selectLayer(_ id: UUID, shift: Bool = false, command: Bool = false) {
        let previousPrimary = selectedLayerID
        defer { if previousPrimary != selectedLayerID { selectedEditTarget = .content } }
        guard page.layers.contains(where: { $0.id == id }) else { return }
        if shift, let primaryID = selectedLayerID {
            let displayed = page.layerDisplayEntries.map(\.id)
            guard let start = displayed.firstIndex(of: primaryID),
                  let end = displayed.firstIndex(of: id) else { return }
            var selection = selectedLayerIDs
            if start != end {
                let step = start < end ? 1 : -1
                for index in stride(from: start + step, through: end, by: step) {
                    let next = displayed[index]
                    if !selection.contains(next) { selection.append(next) }
                }
            }
            selectedLayerIDs = selection
        } else if command, !selectedLayerIDs.isEmpty {
            if let index = selectedLayerIDs.firstIndex(of: id) {
                if selectedLayerIDs.count > 1 { selectedLayerIDs.remove(at: index) }
            } else {
                selectedLayerIDs.append(id)
            }
        } else {
            selectedLayerIDs = [id]
        }
    }

    func selectLayerTarget(_ id: UUID, target: LayerEditTarget,
                           shift: Bool = false, command: Bool = false) {
        endStroke()
        cancelSelection()
        selectLayer(id, shift: shift, command: command)
        if selectedLayerID == id, target == .content || selectedLayer?.hasMask == true {
            selectedEditTarget = target
        }
    }

    var canAddLayerMask: Bool {
        guard let layer = selectedLayer else { return false }
        return !layer.hasMask && !page.isEffectivelyLocked(layer.id)
    }

    func addLayerMask() {
        guard canAddLayerMask, let id = selectedLayerID,
              let index = page.layers.firstIndex(where: { $0.id == id }) else { return }
        endStroke()
        cancelSelection()
        endLayerPropertyEdit()
        var updated = page.layers
        updated[index].hasMask = true
        perform(.replaceLayerStack(updated))
        selectedEditTarget = .mask
    }

    func useColorPreset(_ index: Int) {
        guard colorPresets.indices.contains(index) else { return }
        let color = colorPresets[index]
        endStroke()
        usesTransparentColor = false
        var updated = brush
        updated.red = color.red; updated.green = color.green; updated.blue = color.blue
        updated.opacity = color.opacity
        brush = updated
    }

    func storeColorPreset(_ index: Int) {
        guard colorPresets.indices.contains(index) else { return }
        colorPresets[index] = AppColor(brush)
        AppToolPreferences.saveColorPresets(colorPresets)
    }

    private var editingBrush: BrushConfiguration {
        var result = brush
        if selectedEditTarget == .mask {
            let gray = min(1, max(0, brush.red * 0.2126 + brush.green * 0.7152 + brush.blue * 0.0722))
            result.red = gray; result.green = gray; result.blue = gray
        }
        return result
    }

    var hasSelection: Bool { renderer.selection != nil }

    func fillBucket(at point: CGPoint) {
        guard manifest.purpose != .unrestricted, !isFilling, renderer.isInsideCanvas(point), let layer = selectedLayer,
              (selectedEditTarget == .mask ? layer.hasMask : layer.kind == .paint),
              page.isEffectivelyVisible(layer.id), !page.isEffectivelyLocked(layer.id) else { return }
        endStroke(); endLayerPropertyEdit(); cancelSelection()
        let target = selectedEditTarget
        let source = renderer.snapshot(keys: Set(renderer.tileKeys.filter { $0.layerID == layer.id && $0.target == target }))
        let reference = Dictionary(uniqueKeysWithValues: source.map { (SelectionTileKey(x: $0.key.x, y: $0.key.y), $0.value) })
        let selection = renderer.selectionReadback()
        let settings = bucketSettings.validated, width = page.width, height = page.height
        let pageID = page.id, revision = historyRevision, color = editingBrush, erases = usesTransparentColor
        isFilling = true
        Task {
            let spans = await Task.detached(priority: .userInitiated) {
                BucketRegionResolver.resolve(width: width, height: height, x: Int(point.x), y: Int(point.y), target: target,
                    source: reference, settings: settings, selection: selection.tiles, selectionDefault: selection.defaultCoverage)
            }.value
            isFilling = false
            // Any intervening document/selection change invalidates the captured operation.
            guard page.id == pageID, historyRevision == revision, selectedLayerID == layer.id,
                  selectedEditTarget == target, page.isEffectivelyVisible(layer.id), !page.isEffectivelyLocked(layer.id), !spans.isEmpty else { return }
            perform(.bucketFill(BucketFillCommand(layerID: layer.id, spans: spans, brush: color, target: target, erases: erases)))
        }
    }

    var selectedCurvesWillEnable: Bool { !selectedLayers.allSatisfy { $0.curves?.isEnabled == true } }
    func toggleSelectedCurves() {
        guard !selectedLayerIDs.isEmpty else { return }
        endLayerPropertyEdit()
        let enabled = selectedCurvesWillEnable, ids = Set(selectedLayerIDs)
        var updated = page.layers
        for i in updated.indices where ids.contains(updated[i].id) {
            var effect = updated[i].curves ?? LayerCurveEffect()
            effect.isEnabled = enabled; updated[i].curves = effect
        }
        perform(.replaceLayerStack(updated))
    }
    func previewLayerCurve(channel: LayerCurveEffect.Channel, values: [Double]) {
        previewLayerProperties { layer in
            var effect = layer.curves ?? LayerCurveEffect(isEnabled: false)
            effect[channel] = values; layer.curves = effect
        }
    }

    var selectedToneWillEnable: Bool {
        !selectedLayers.allSatisfy { $0.tone?.isEnabled == true }
    }

    func toggleSelectedTone() {
        guard !selectedLayerIDs.isEmpty else { return }
        endLayerPropertyEdit()
        let enabled = selectedToneWillEnable
        let ids = Set(selectedLayerIDs)
        var updated = page.layers
        for index in updated.indices where ids.contains(updated[index].id) {
            var tone = updated[index].tone ?? LayerToneEffect()
            tone.isEnabled = enabled
            updated[index].tone = tone
        }
        perform(.replaceLayerStack(updated))
    }

    func previewLayerTone(frequency: Double? = nil, angle: Double? = nil, density: Double? = nil) {
        previewLayerProperties { layer in
            var tone = layer.tone ?? LayerToneEffect(isEnabled: false)
            if let frequency { tone.frequency = min(120, max(10, frequency)) }
            if let angle { tone.angle = min(180, max(0, angle)) }
            if let density { tone.density = min(1, max(0, density)) }
            layer.tone = tone
        }
    }

    func renameLayer(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        endStroke()
        endLayerPropertyEdit()
        guard let index = page.layers.firstIndex(where: { $0.id == id }),
              page.layers[index].name != name else { return }
        var updated = page.layers
        updated[index].name = name
        perform(.replaceLayerStack(updated))
    }

    func beginLayerPropertyEdit(_ id: UUID) {
        guard layerPropertyOriginal == nil, page.layers.contains(where: { $0.id == id }) else { return }
        endStroke()
        layerPropertyOriginal = page.layers
        layerPropertyTargets = Set(selectedLayerIDs.contains(id) ? selectedLayerIDs : [id])
    }

    func previewLayerOpacity(_ opacity: Double) {
        previewLayerProperties { $0.opacity = min(1, max(0, opacity)) }
    }

    func previewLayerBlendMode(_ mode: LayerBlendMode) {
        previewLayerProperties { $0.blendMode = mode }
    }

    private func previewLayerProperties(_ edit: (inout LayerRecord) -> Void) {
        guard layerPropertyOriginal != nil else { return }
        var updated = page.layers
        for index in updated.indices where layerPropertyTargets.contains(updated[index].id) {
            edit(&updated[index])
        }
        guard updated != page.layers else { return }
        page.layers = updated
        renderer.page = page
        renderer.view?.setNeedsDisplay()
    }

    func endLayerPropertyEdit(commit: Bool = true) {
        guard let original = layerPropertyOriginal else { return }
        let updated = page.layers
        layerPropertyOriginal = nil
        layerPropertyTargets = []
        page.layers = original
        renderer.page = page
        if commit, updated != original { perform(.replaceLayerStack(updated)) }
        else { renderer.view?.setNeedsDisplay() }
    }

    func addLayer() {
        insertLayer(kind: .paint)
    }

    func addFolder() {
        insertLayer(kind: .folder)
    }

    private func insertLayer(kind: LayerRecord.Kind) {
        cancelStroke()
        let count = page.layers.filter { $0.kind == kind }.count + 1
        var layer = LayerRecord(name: kind == .folder ? L10n.format("文件夹 %@", "\(count)") : L10n.format("图层 %@", "\(count)"), kind: kind)
        var updated = page.layers
        if let selectedLayerID,
           let selected = page.layers.first(where: { $0.id == selectedLayerID }) {
            let intendedParent = selected.kind == .folder ? selected.id : selected.parentID
            layer.parentID = intendedParent.flatMap { page.isEffectivelyLocked($0) ? nil : $0 }
            let index = page.subtreeRange(of: selected.id)?.upperBound ?? updated.count
            updated.insert(layer, at: layer.parentID == intendedParent ? index : updated.count)
        } else {
            updated.append(layer)
        }
        perform(.replaceLayerStack(updated))
        selectedLayerIDs = [layer.id]
        selectedEditTarget = .content
    }

    func deleteSelectedLayer() {
        guard canDeleteSelection else { return }
        cancelStroke()
        cancelSelection()
        endLayerPropertyEdit()
        if selectedEditTarget == .mask, let id = selectedLayerID,
           let index = page.layers.firstIndex(where: { $0.id == id }) {
            var updated = page.layers
            updated[index].hasMask = false
            perform(.replaceLayerStack(updated))
            return
        }
        var removed = Set<UUID>()
        for id in selectedLayerIDs {
            guard let range = page.subtreeRange(of: id) else { continue }
            removed.formUnion(page.layers[range].map(\.id))
        }
        var updated = page.layers
        updated.removeAll { removed.contains($0.id) }
        perform(.replaceLayerStack(updated))
    }

    var canClearSelectedTarget: Bool {
        guard let layer = selectedLayer, !page.isEffectivelyLocked(layer.id) else { return false }
        return selectedEditTarget == .mask ? layer.hasMask : layer.kind == .paint
    }

    func clearSelectedTarget() {
        guard canClearSelectedTarget, let id = selectedLayerID else { return }
        endStroke()
        cancelSelection()
        endLayerPropertyEdit()
        perform(.clearLayer(ClearLayerCommand(canvasOffset: renderer.layerOffset(id), layerID: id, target: selectedEditTarget)))
    }

    private func canDeleteLayer(_ id: UUID) -> Bool {
        guard !page.isEffectivelyLocked(id), let range = page.subtreeRange(of: id) else { return false }
        return !page.layers[range].contains { $0.isLocked }
    }

    func moveLayer(_ id: UUID, relativeTo targetID: UUID, placement: LayerDropPlacement) {
        cancelStroke()
        let requested = selectedLayerIDs.contains(id) ? selectedLayerIDs : [id]
        guard let updated = page.movingLayers(requested, relativeTo: targetID,
                                              placement: placement) else { return }
        perform(.replaceLayerStack(updated))
    }

    func toggleVisibility(_ id: UUID) {
        let targets = selectedLayerIDs.contains(id) ? selectedLayerIDs : [id]
        let layers = targets.compactMap { target in page.layers.first(where: { $0.id == target }) }
        guard !layers.isEmpty else { return }
        let makeVisible = layers.allSatisfy { !$0.isVisible }
        var updated = page.layers
        for index in updated.indices where targets.contains(updated[index].id) {
            updated[index].isVisible = makeVisible
        }
        perform(.replaceLayerStack(updated))
    }

    func toggleLock(_ id: UUID) {
        let targets = selectedLayerIDs.contains(id) ? selectedLayerIDs : [id]
        let layers = targets.compactMap { target in page.layers.first(where: { $0.id == target }) }
        guard !layers.isEmpty else { return }
        let lock = !layers.allSatisfy(\.isLocked)
        cancelStroke()
        var updated = page.layers
        for index in updated.indices where targets.contains(updated[index].id) {
            updated[index].isLocked = lock
        }
        perform(.replaceLayerStack(updated))
    }

    func toggleSelectedLock() {
        guard let selectedLayerID else { return }
        toggleLock(selectedLayerID)
    }

    var canToggleAlphaLock: Bool {
        selectedLayerIDs.contains { id in
            page.layers.first(where: { $0.id == id })?.kind == .paint
        }
    }

    var isSelectedAlphaLocked: Bool {
        let paints = selectedLayerIDs.compactMap { id in page.layers.first(where: { $0.id == id && $0.kind == .paint }) }
        return !paints.isEmpty && paints.allSatisfy(\.isAlphaLocked)
    }

    func toggleSelectedAlphaLock() {
        let targets = selectedLayerIDs.filter { id in
            page.layers.first(where: { $0.id == id })?.kind == .paint
        }
        guard !targets.isEmpty else { return }
        let lock = !isSelectedAlphaLocked
        cancelStroke()
        var updated = page.layers
        for index in updated.indices where targets.contains(updated[index].id) {
            updated[index].isAlphaLocked = lock
        }
        perform(.replaceLayerStack(updated))
    }

    var canToggleClipping: Bool {
        !selectedLayerIDs.isEmpty
    }

    var isSelectedClipped: Bool {
        let targets = selectedLayerIDs.compactMap { id in page.layers.first(where: { $0.id == id }) }
        return !targets.isEmpty && targets.allSatisfy(\.isClippedToBelow)
    }

    func toggleSelectedClipping() {
        let targets = selectedLayerIDs
        guard !targets.isEmpty else { return }
        let clip = !isSelectedClipped
        cancelStroke()
        var updated = page.layers
        for index in updated.indices where targets.contains(updated[index].id) {
            updated[index].isClippedToBelow = clip
        }
        perform(.replaceLayerStack(updated))
    }

    var canCopy: Bool {
        freeTransform == nil && selectedLayer?.kind == .paint
    }

    var canPaste: Bool {
        freeTransform == nil && hasClipboard
    }

    func copySelectionOrLayer() {
        guard canCopy, let id = selectedLayerID else { return }
        endStroke()
        endLayerPropertyEdit()
        if let copied = renderer.copyLayerOrSelection(layerID: id) {
            clipboard = copied
            hasClipboard = true
        }
    }

    func pasteClipboard() {
        guard canPaste, let clipboard else { return }
        endStroke()
        endLayerPropertyEdit()
        let beforeLayers = page.layers
        var afterLayers = page.layers
        let newLayer: LayerRecord
        let insertIndex: Int
        if let selected = selectedLayer, let idx = afterLayers.firstIndex(where: { $0.id == selected.id }) {
            let parentID = selected.kind == .folder ? selected.id : selected.parentID
            newLayer = LayerRecord(name: clipboard.name + L10n.text(" 副本"), parentID: parentID)
            insertIndex = selected.kind == .folder ? idx : idx + 1
        } else {
            newLayer = LayerRecord(name: clipboard.name + L10n.text(" 副本"))
            insertIndex = afterLayers.count
        }
        afterLayers.insert(newLayer, at: min(insertIndex, afterLayers.count))
        let transaction = renderer.pasteClipboard(clipboard, intoLayerID: newLayer.id,
                                                  beforeLayers: beforeLayers, afterLayers: afterLayers,
                                                  label: L10n.text("edit.paste"))
        if perform(.gpuTransaction(transaction)) {
            selectLayer(newLayer.id, shift: false, command: false)
        }
    }

    private func mergeDownTarget(for id: UUID) -> LayerRecord? {
        guard let idx = page.layers.firstIndex(where: { $0.id == id }) else { return nil }
        let parentID = page.layers[idx].parentID
        return page.layers.prefix(idx).last(where: { $0.parentID == parentID })
    }

    var isDefaultMergeDown: Bool {
        selectedLayerIDs.count == 1 && selectedLayer?.kind != .folder
    }

    var canMergeDefault: Bool {
        guard freeTransform == nil, !selectedLayerIDs.isEmpty else { return false }
        if isDefaultMergeDown {
            guard let id = selectedLayerID, !page.isEffectivelyLocked(id),
                  let lower = mergeDownTarget(for: id), !page.isEffectivelyLocked(lower.id) else { return false }
            return true
        }
        let ids = expandedLayerIDs(for: selectedLayerIDs)
        return !ids.isEmpty && !ids.contains(where: { page.isEffectivelyLocked($0) })
    }

    var canMergeVisible: Bool {
        guard freeTransform == nil else { return false }
        let visible = page.layers.filter { page.isEffectivelyVisible($0.id) }
        return visible.count >= 2 && !visible.contains(where: { page.isEffectivelyLocked($0.id) })
    }

    private func expandedLayerIDs(for requested: [UUID]) -> Set<UUID> {
        var result = Set<UUID>()
        for id in requested {
            if let range = page.subtreeRange(of: id) {
                for layer in page.layers[range] { result.insert(layer.id) }
            } else {
                result.insert(id)
            }
        }
        return result
    }

    func mergeDefault() {
        guard canMergeDefault else { return }
        endStroke()
        endLayerPropertyEdit()
        let sourceIDs: Set<UUID>
        let mergedName: String
        let mergedParent: UUID?
        let label: String
        if isDefaultMergeDown, let id = selectedLayerID, let lower = mergeDownTarget(for: id) {
            sourceIDs = expandedLayerIDs(for: [id, lower.id])
            mergedName = lower.name
            mergedParent = lower.parentID
            label = L10n.text("layer.merge.down")
        } else {
            sourceIDs = expandedLayerIDs(for: selectedLayerIDs)
            mergedName = selectedLayer?.name ?? L10n.text("layer.merge.selected")
            mergedParent = selectedLayer?.parentID
            label = L10n.text("layer.merge.selected")
        }
        commitMerge(sourceIDs: sourceIDs, name: mergedName, parentID: mergedParent, label: label)
    }

    func mergeVisible() {
        guard canMergeVisible else { return }
        endStroke()
        endLayerPropertyEdit()
        let visibleIDs = Set(page.layers.filter { page.isEffectivelyVisible($0.id) }.map(\.id))
        commitMerge(sourceIDs: visibleIDs, name: L10n.text("layer.merge.visible"), parentID: nil, label: L10n.text("layer.merge.visible"))
    }

    private func commitMerge(sourceIDs: Set<UUID>, name: String, parentID: UUID?, label: String) {
        let beforeLayers = page.layers
        guard let highestIndex = beforeLayers.lastIndex(where: { sourceIDs.contains($0.id) }) else { return }
        let resolvedParent = parentID.flatMap { sourceIDs.contains($0) ? nil : $0 }
        let mergedLayer = LayerRecord(name: name, parentID: resolvedParent)
        var afterLayers: [LayerRecord] = []
        for (index, layer) in beforeLayers.enumerated() {
            if index == highestIndex { afterLayers.append(mergedLayer) }
            if !sourceIDs.contains(layer.id) { afterLayers.append(layer) }
        }
        guard let transaction = renderer.mergeLayers(sourceIDs: sourceIDs, into: mergedLayer.id,
                                                     beforeLayers: beforeLayers, afterLayers: afterLayers,
                                                     label: label) else { return }
        let before = transaction.patches.compactMap(\.before)
        if perform(.gpuTransaction(transaction)) {
            selectLayer(mergedLayer.id, shift: false, command: false)
            Task { await GPUHistoryArchiver.shared.enqueue(before) }
        }
    }

    var selectedGuide: DrawingGuide? {
        if let id = editingGuideID, let found = page.guides.first(where: { $0.id == id }) { return found }
        return page.guides.last(where: \.isEnabled) ?? page.guides.last
    }

    var editingGuide: DrawingGuide? {
        isEditingGuideOnCanvas ? selectedGuide : nil
    }

    func addGuide(_ kind: DrawingGuideKind) {
        let geometry = renderer.viewportGeometry
        let center = geometry.size.width > 0
            ? renderer.canvasPoint(from: CGPoint(x: geometry.size.width * 0.5, y: geometry.size.height * 0.5))
            : CGPoint(x: CGFloat(page.width) * 0.5, y: CGFloat(page.height) * 0.5)
        var guide = DrawingGuide.make(kind, center: center, canvasSize: CGSize(width: page.width, height: page.height))
        if kind == .perspectiveEdges {
            let existingEdges = page.guides.filter { $0.kind == .perspectiveEdges }.count
            guide.colorIndex = existingEdges % 3
            for i in page.guides.indices where page.guides[i].kind != .perspectiveEdges {
                page.guides[i].isEnabled = false
            }
        } else {
            for i in page.guides.indices { page.guides[i].isEnabled = false }
        }
        page.guides.append(guide)
        renderer.page = page
        editingGuideID = guide.id
        isEditingGuideOnCanvas = true
        needsSave = true
    }

    func toggleGuide(_ id: UUID) {
        guard let idx = page.guides.firstIndex(where: { $0.id == id }) else { return }
        let kind = page.guides[idx].kind
        let willEnable = !page.guides[idx].isEnabled
        if willEnable {
            for i in page.guides.indices {
                if kind == .perspectiveEdges && page.guides[i].kind == .perspectiveEdges { continue }
                page.guides[i].isEnabled = false
            }
            editingGuideID = id
        } else if editingGuideID == id {
            isEditingGuideOnCanvas = false
        }
        page.guides[idx].isEnabled = willEnable
        renderer.page = page
        needsSave = true
    }

    func updateGuide(_ guide: DrawingGuide) {
        guard let idx = page.guides.firstIndex(where: { $0.id == guide.id }) else { return }
        page.guides[idx] = guide
        renderer.page = page
        needsSave = true
    }

    func deleteGuide(_ id: UUID) {
        page.guides.removeAll { $0.id == id }
        if editingGuideID == id {
            editingGuideID = page.guides.last?.id
            if editingGuideID == nil { isEditingGuideOnCanvas = false }
        }
        renderer.page = page
        needsSave = true
    }

    var canStartFreeTransform: Bool {
        guard freeTransform == nil,
              let layer = selectedLayer,
              layer.kind == .paint,
              selectedEditTarget == .content,
              !page.isEffectivelyLocked(layer.id) else { return false }
        return true
    }

    func beginFreeTransform() {
        guard canStartFreeTransform, let id = selectedLayerID else { return }
        endStroke()
        endLayerPropertyEdit()
        cancelSelection()
        if let state = renderer.beginFreeTransform(layerID: id, target: selectedEditTarget) {
            freeTransform = state
        }
    }

    func updateFreeTransform(_ state: FreeTransformState) {
        guard freeTransform != nil else { return }
        freeTransform = state
        renderer.updateFreeTransform(state)
    }

    func cancelFreeTransform() {
        guard freeTransform != nil else { return }
        freeTransform = nil
        renderer.cancelFreeTransform()
    }

    func commitFreeTransform() {
        guard freeTransform != nil else { return }
        freeTransform = nil
        guard let transaction = renderer.commitFreeTransform() else { return }
        let before = transaction.patches.compactMap(\.before)
        _ = perform(.gpuTransaction(transaction))
        Task { await GPUHistoryArchiver.shared.enqueue(before) }
    }

    func undo() {
        cancelFreeTransform()
        endLayerPropertyEdit()
        cancelStroke()
        cancelSelection()
        guard history.canUndo else { return }
        let command = history.commands[history.cursor - 1]
        if case .gpuTransaction(let transaction)=command {
            do {
                try renderer.validateGPUTransaction(transaction,forward:false)
                page.layers=transaction.beforeLayers; renderer.page=page
                renderer.installGPUTransaction(transaction,forward:false)
                reconcileLayerSelection()
            } catch { message=error.localizedDescription; return }
        } else if !rebuild(to:history.cursor-1) { return }
        history.cursor -= 1
        historyRevision += 1
        if case .selection = command { return }
        if case .gpuTransaction = command {} else { renderer.markAllTilesDirty() }
        needsSave = true
    }

    func redo() {
        endLayerPropertyEdit()
        cancelStroke()
        cancelSelection()
        guard history.canRedo else { return }
        let command = history.commands[history.cursor]
        if case .gpuTransaction(let transaction)=command {
            do {
                try renderer.validateGPUTransaction(transaction,forward:true)
                page.layers=transaction.afterLayers; renderer.page=page
                renderer.installGPUTransaction(transaction,forward:true)
                reconcileLayerSelection()
            } catch { message=error.localizedDescription; return }
        } else if !rebuild(to:history.cursor+1) { return }
        history.cursor += 1
        historyRevision += 1
        if case .selection = command { return }
        if case .gpuTransaction = command {} else { renderer.markAllTilesDirty() }
        needsSave = true
    }

    @discardableResult
    func saveNow() -> Bool {
        endLayerPropertyEdit()
        if activeStroke != nil { endStroke() }
        return persist()
    }

    func addPage(at index: Int, isSpread: Bool) {
        guard (0...manifest.pageIDs.count).contains(index), saveNow() else { return }
        do {
            if manifest.pageStructure == .cards {
                let newPage = PageRecord.blank(name: L10n.text("新页面"), width: page.width, height: page.height,
                    boundary: manifest.initialBoundary ?? page.boundary, surface: page.pageSurface)
                let preview = try MetalCanvasRenderer(page: newPage).projectThumbnailPNG()
                var updated = manifest
                try store.insertPage(newPage, at: index, into: &updated, thumbnail: preview)
                manifest = updated; pageThumbnails[newPage.id] = UIImage(data: preview)
                return
            }
            var layout = manifest.singlePageLayout ?? page.comicLayout
            layout?.pageSpan = isSpread ? 2 : 1
            let singleWidth = page.isDoublePage ? Int(page.contentRect.width) / 2 : page.width
            let width = layout?.canvasWidthPixels ?? (singleWidth * (isSpread ? 2 : 1))
            let height = layout?.canvasHeightPixels ?? page.height
            guard width <= 16384, height <= 16384 else {
                message = L10n.text("对开画布尺寸超出当前支持的 16384 px 上限，请使用较小的单页尺寸或分辨率。")
                return
            }
            let newPage = PageRecord.blank(name: L10n.text("新页面"), width: width, height: height,
                                            comicLayout: layout, isSpread: isSpread)
            let thumbnail = PageThumbnail.whitePNG(for: CGSize(width: width, height: height))
            var updated = manifest
            try store.insertPage(newPage, at: index, into: &updated, thumbnail: thumbnail)
            manifest = updated
            pageThumbnails[newPage.id] = UIImage(data: thumbnail)
        } catch {
            message = L10n.format("无法新增页面：%@", "\(error.localizedDescription)")
        }
    }

    func movePage(_ id: UUID, to insertionIndex: Int) {
        guard let source = manifest.pageIDs.firstIndex(of: id),
              (0...manifest.pageIDs.count).contains(insertionIndex) else { return }
        var order = manifest.pageIDs
        order.remove(at: source)
        order.insert(id, at: insertionIndex - (source < insertionIndex ? 1 : 0))
        guard order != manifest.pageIDs else { return }
        manifest.pageIDs = order
        needsSave = true
    }

    func mergePartner(for id: UUID) -> UUID? {
        for container in PageContainer.arrange(manifest) {
            if case .page(let right, _) = container.right,
               case .page(let left, _) = container.left, container.spreadID == nil {
                if id == right { return left }
                if id == left { return right }
            }
        }
        return nil
    }

    func mergePages(_ id: UUID) {
        guard let partner = mergePartner(for: id), saveNow() else { return }
        do {
            let ids = [id, partner].sorted {
                manifest.pageIDs.firstIndex(of: $0)! < manifest.pageIDs.firstIndex(of: $1)!
            }
            let r = try store.loadPage(ids[0]), l = try store.loadPage(ids[1])
            let output = try PageConversion.merge(right: ConvertedPage(page: r.0, tiles: r.1),
                                                  left: ConvertedPage(page: l.0, tiles: l.1))
            try replacePages(ids, outputs: [output])
        } catch { message = L10n.format("合并失败：%@", "\(error.localizedDescription)") }
    }

    func splitPage(_ id: UUID) {
        guard manifest.spreadPageIDs.contains(id), saveNow() else { return }
        do {
            let source = try store.loadPage(id)
            try replacePages([id], outputs: PageConversion.split(ConvertedPage(page: source.0, tiles: source.1)))
        } catch { message = L10n.format("拆分失败：%@", "\(error.localizedDescription)") }
    }

    func deletePage(_ id: UUID) {
        guard manifest.pageIDs.contains(id), saveNow() else { return }
        do {
            // Keep an editable project when deleting its last page.
            let outputs: [ConvertedPage] = manifest.pageIDs.count == 1 ?
                [ConvertedPage(page: .blank(width: page.width, height: page.height,
                    comicLayout: page.comicLayout, isSpread: page.isDoublePage, boundary: page.boundary, surface: page.pageSurface), tiles: [:])] : []
            try replacePages([id], outputs: outputs)
        } catch { message = L10n.format("删除失败：%@", "\(error.localizedDescription)") }
    }

    private func replacePages(_ ids: [UUID], outputs: [ConvertedPage]) throws {
        plugins.close()
        guard let index = manifest.pageIDs.firstIndex(where: { ids.contains($0) }) else { return }
        var updated = manifest
        updated.pageIDs.removeAll { ids.contains($0) }
        updated.pageIDs.insert(contentsOf: outputs.map { $0.page.id }, at: index)
        updated.spreadPageIDs.removeAll { ids.contains($0) }
        updated.spreadPageIDs.append(contentsOf: outputs.filter { $0.page.isDoublePage }.map { $0.page.id })
        if ids.contains(page.id) {
            updated.selectedPageID = outputs.first?.page.id ?? updated.pageIDs[min(index, updated.pageIDs.count - 1)]
        }
        var thumbnails: [UUID: Data] = [:]
        for output in outputs {
            let preview = try MetalCanvasRenderer(page: output.page)
            preview.restore(output.tiles)
            thumbnails[output.page.id] = try preview.projectThumbnailPNG()
        }
        // Resolve the next current page before committing or deleting source files.
        let next: ConvertedPage? = ids.contains(page.id) ?
            (try outputs.first ?? { let loaded = try store.loadPage(updated.selectedPageID)
                return ConvertedPage(page: loaded.0, tiles: loaded.1) }()) : nil
        try store.replacePages(with: outputs, removing: ids, manifest: updated, thumbnails: thumbnails)
        if let next { switchTo(page: next.page, tiles: next.tiles, manifest: updated) }
        else { manifest = updated }
        for id in ids { pageThumbnails.removeValue(forKey: id) }
        for (id, data) in thumbnails { pageThumbnails[id] = UIImage(data: data) }
        needsSave = false
    }

    func setStartingSide(_ side: PageStartSide) {
        guard manifest.startingSide != side else { return }
        manifest.startingSide = side
        needsSave = true
    }

    @discardableResult
    func selectPage(_ id: UUID) -> Bool {
        endLayerPropertyEdit()
        guard manifest.pageIDs.contains(id) else { return false }
        guard id != page.id else { return true }
        plugins.close()
        cancelStroke()
        cancelSelection()
        guard persist() else { return false }
        do {
            let (newPage, archive) = try store.loadPageIndex(id)
            var updated = manifest
            updated.selectedPageID = id
            try store.saveManifest(updated)
            try switchTo(page: newPage, archive: archive, manifest: updated)
            needsSave = true
            return persist()
        } catch {
            message = L10n.format("无法打开页面：%@", "\(error.localizedDescription)")
            return false
        }
    }

    func refreshCurrentPageThumbnail() {
        do {
            pageThumbnails[page.id] = UIImage(data: try renderer.projectThumbnailPNG())
        } catch {
            message = L10n.format("无法生成页面缩略图：%@", "\(error.localizedDescription)")
        }
    }

    func loadPageThumbnail(_ id: UUID) {
        guard manifest.pageIDs.contains(id), pageThumbnails[id] == nil else { return }
        if id == page.id {
            refreshCurrentPageThumbnail()
            return
        }
        if let data = store.pageThumbnail(id), let image = UIImage(data: data) {
            pageThumbnails[id] = image
            return
        }
        // Generate missing thumbnails lazily for older projects, using a separate
        // renderer so the open page, its history and viewport stay intact.
        do {
            let (record, tiles) = try store.loadPageIndex(id)
            let thumbnailRenderer = try MetalCanvasRenderer(page: record,supportsParallax:manifest.purpose == .unrestricted)
            try thumbnailRenderer.restore(tiles)
            let data = try thumbnailRenderer.projectThumbnailPNG()
            try store.savePageThumbnail(data, pageID: id)
            pageThumbnails[id] = UIImage(data: data)
        } catch {
            message = L10n.format("无法读取页面缩略图：%@", "\(error.localizedDescription)")
        }
    }

    func exportPNG(cropToContent: Bool) {
        do {
            let data = try renderer.exportPNG(cropToContent: cropToContent)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(L10n.format("Mangar-第%@页-%@.png", "\(pageNumber)", "\(UUID().uuidString)"))
            try data.write(to: url, options: .atomic)
            exportURL = url
        } catch {
            message = L10n.format("PNG 导出失败：%@", "\(error.localizedDescription)")
        }
    }

    func mappedPressure(_ pressure: CGFloat) -> Double {
        pressureCurve.map(Double(pressure))
    }

    private func sample(_ point: CGPoint, _ pressure: CGFloat, time: Double,
                        altitude: CGFloat, azimuth: CGFloat) -> StrokeSample {
        StrokeSample(x: Double(point.x), y: Double(point.y), pressure: mappedPressure(pressure),
                     time: time, altitude: Double(altitude), azimuth: Double(azimuth))
    }

    @discardableResult
    private func perform(_ command: EditCommand) -> Bool {
        endLayerPropertyEdit()
        do {
            try EditorMutationService.validate(command, page: page)
            // Prepare compaction before touching the current document or Redo branch.
            let next = try historyAppending(command)
            try apply(command)
            history = next
            if case .gpuTransaction(let transaction)=command {
                let versions=transaction.versions
                Task { await GPUHistoryArchiver.shared.enqueue(versions) }
            }
            reconcileLayerSelection()
            historyRevision += 1
            if case .selection = command { return true }
            needsSave = true
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    private func historyAppending(_ command: EditCommand) throws -> CommandHistory {
        var next = history
        next.commands = Array(next.commands.prefix(next.cursor))
        next.commands.append(command)
        next.cursor = next.commands.count
        while next.commands.count > next.limit || next.rasterByteCount > EditorMutationService.historyByteBudget {
            if case .gpuTransaction(let transaction)=next.commands[0] {
                var checkpoint=next.checkpoint
                checkpoint.archive=try checkpoint.archive?.clone()
                for patch in transaction.patches {
                    checkpoint.archive?.remove(patch.key); checkpoint.tiles.removeValue(forKey:patch.key)
                    checkpoint.gpuTiles[patch.key]=patch.after
                }
                checkpoint.page.layers=transaction.afterLayers
                next.checkpoint=checkpoint
            } else { next.checkpoint = try prepareRebuild(history:next,count:1) }
            next.commands.removeFirst()
            next.cursor -= 1
        }
        return next
    }

    private func prepareRebuild(history source: CommandHistory, count: Int) throws -> DocumentCheckpoint {
        let staged = try MetalCanvasRenderer(page: source.checkpoint.page, supportsParallax: renderer.supportsParallax)
        try staged.installGPUCheckpoint(source.checkpoint)
        var record = source.checkpoint.page
        for command in source.commands.prefix(count) {
            try EditorMutationService.apply(command, page: &record, renderer: staged)
        }
        staged.page=record
        let checkpoint=try staged.gpuCheckpoint()
        let versions=Array(checkpoint.gpuTiles.values)
        Task { await GPUHistoryArchiver.shared.enqueue(versions) }
        return checkpoint
    }

    @discardableResult
    private func rebuild(to count: Int) -> Bool {
        do {
            let ready = try prepareRebuild(history: history, count: count)
            try renderer.installGPUCheckpoint(ready)
            page = ready.page
            renderer.page = page
            reconcileLayerSelection()
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    private func reconcileLayerSelection() {
        let previousPrimary = selectedLayerID
        let existing = Set(page.layers.map(\.id))
        let kept = selectedLayerIDs.filter { existing.contains($0) }
        selectedLayerIDs = kept.isEmpty ? page.layers.last.map { [$0.id] } ?? [] : kept
        if previousPrimary != selectedLayerID || selectedLayer?.hasMask != true { selectedEditTarget = .content }
    }

    func setPageSurface(_ surface: PageSurface) {
        endStroke()
        let value = surface.normalized
        guard value != page.pageSurface else { return }
        perform(.setPageSurface(value))
    }

    private func apply(_ command: EditCommand) throws {
        try EditorMutationService.apply(command, page: &page, renderer: renderer)
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            if !needsSave && renderer.dirtyTileKeys.isEmpty &&
                !store.requiresFullSnapshot(page.id) && store.hasThumbnail {
                PageRenderCacheBuilder.shared.schedule(store:store,pageID:page.id)
                return true
            }
            renderer.prepareForReadback()
            let allKeys = renderer.tileKeys
            let keys = store.requiresFullSnapshot(page.id) ? allKeys : renderer.dirtyTileKeys
            let changed = renderer.snapshot(keys: keys)
            let thumbnail = try renderer.projectThumbnailPNG()
            try renderer.checkStorageIntegrity()
            try store.save(manifest: manifest, page: page, changedTiles: changed,
                           allTileKeys: allKeys, thumbnail: thumbnail, tileBounds: renderer.tileContentBounds)
            pageThumbnails[page.id] = UIImage(data: thumbnail)
            renderer.clearSavedDirtyTiles()
            needsSave = false
            PageRenderCacheBuilder.shared.schedule(store:store,pageID:page.id)
            return true
        } catch {
            message = L10n.format("保存失败：%@", "\(error.localizedDescription)")
            return false
        }
    }

    private func switchTo(page newPage: PageRecord, archive: CanvasTileArchive, manifest newManifest: ProjectManifest) throws {
        endLayerPropertyEdit(commit:false)
        manifest = newManifest; page = newPage; renderer.page = newPage
        try renderer.restore(archive); renderer.resetViewport()
        selectedLayerIDs = newPage.layers.last.map { [$0.id] } ?? []; selectedEditTarget = .content
        history = CommandHistory(checkpoint:DocumentCheckpoint(page:newPage,archive:archive)); historyRevision += 1
    }

    private func switchTo(page newPage: PageRecord, tiles: [TileKey: Data],
                          manifest newManifest: ProjectManifest) {
        endLayerPropertyEdit(commit: false)
        manifest = newManifest
        page = newPage
        renderer.page = newPage
        renderer.restore(tiles)
        renderer.resetViewport()
        selectedLayerIDs = newPage.layers.last.map { [$0.id] } ?? []
        selectedEditTarget = .content
        history = CommandHistory(checkpoint: DocumentCheckpoint(page: newPage, tiles: tiles))
        historyRevision += 1
    }
    func preparePluginInput() throws -> (PluginInput,[UInt8]?) {
        endStroke(); endLayerPropertyEdit(); cancelSelection(); releaseModifiers()
        guard !isFilling, selectedEditTarget == .content, let id = selectedLayerID else {
            throw EditorMutationError.unavailable
        }
        let source = PluginSource(sessionID:pluginSessionID,projectID:pluginProjectID,
                                  pageID:page.id,layerID:id,revision:UInt64(historyRevision))
        return try renderer.pluginInput(source:source)
    }

    func validatePluginSource(_ source: PluginSource) throws {
        guard source.sessionID == pluginSessionID, source.projectID == pluginProjectID,
              source.pageID == page.id, source.layerID == selectedLayerID,
              source.revision == UInt64(historyRevision), selectedEditTarget == .content,
              activeStroke == nil, layerPropertyOriginal == nil, regionTool == nil, !isFilling else {
            throw EditorMutationError.staleInput
        }
        try EditorMutationService.validateTarget(source.layerID,target:.content,page:page)
    }

    @discardableResult
    func commitPluginResult(_ result: PluginResult, prepared: [PreparedPluginEdit]) throws -> Bool {
        try validatePluginSource(result.source)
        guard let source = page.layers.first(where: { $0.id == result.source.layerID }),
              !prepared.isEmpty else { throw EditorMutationError.invalidOperation }
        var projected = page
        var patches: [RasterTilePatch] = []
        for edit in prepared {
            switch edit {
            case .image(let name, let tiles):
                guard let sourceIndex = projected.layers.firstIndex(where: { $0.id == source.id }) else {
                    throw EditorMutationError.invalidOperation
                }
                var layer = LayerRecord(name:name,parentID:source.parentID)
                layer.z = source.z; layer.isParallaxEnabled = source.isParallaxEnabled
                projected.layers.insert(layer,at:sourceIndex+1)
                patches += tiles.map { RasterTilePatch(key:TileKey(layerID:layer.id,x:$0.x,y:$0.y),encodedPixels:$0.encodedPixels) }
            case .layer(let operation):
                switch operation {
                case .renameLayer(let id, let name):
                    guard let i = projected.layers.firstIndex(where: { $0.id == id }),
                          !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, name.count <= 256 else {
                        throw EditorMutationError.invalidOperation
                    }
                    projected.layers[i].name = name.trimmingCharacters(in:.whitespacesAndNewlines)
                case .setLayerOpacity(let id, let opacity):
                    guard let i = projected.layers.firstIndex(where: { $0.id == id }), opacity.isFinite, (0...1).contains(opacity) else {
                        throw EditorMutationError.invalidOperation
                    }
                    projected.layers[i].opacity = opacity
                case .setLayerVisibility(let id, let visible):
                    guard let i = projected.layers.firstIndex(where: { $0.id == id }) else { throw EditorMutationError.invalidOperation }
                    projected.layers[i].isVisible = visible
                case .removeLayer(let id):
                    let ids = projected.layers.filter { $0.id == id || projected.isDescendant($0.id,of:id) }.map(\.id)
                    guard !ids.isEmpty, ids.allSatisfy({ !projected.isEffectivelyLocked($0) }) else { throw EditorMutationError.locked }
                    projected.layers.removeAll { ids.contains($0.id) }
                case .createRasterLayer: throw EditorMutationError.invalidOperation
                }
            }
            try EditorMutationService.validateLayers(projected.layers,replacing:page)
        }
        return perform(.rasterTransaction(RasterTransactionCommand(label:result.label,layers:projected.layers,patches:patches)))
    }

    func prepareGPUPluginInvocation() throws -> (PluginGPUInput,PluginGPUContext) {
        endStroke(); endLayerPropertyEdit(); cancelSelection(); releaseModifiers()
        guard !isFilling, let id=selectedLayerID, let primary=selectedLayer else { throw EditorMutationError.unavailable }
        let target: PluginPixelTarget=selectedEditTarget == .mask ? .mask:.content
        guard target != .mask || primary.hasMask else { throw EditorMutationError.unavailable }
        let source=PluginSource(sessionID:pluginSessionID,projectID:pluginProjectID,pageID:page.id,layerID:id,revision:UInt64(historyRevision))
        let capture=GPUPluginSourceCapture(source:source,target:target,selection:renderer.selection,offsets:renderer.pluginLayerOffsets)
        let context=try renderer.makePluginGPUContext(layerBoundsProvider: { [weak self] id,target,context in
            guard let self else { throw PluginGPUError.cancelled }
            return try await self.providePluginGPULayerBounds(id:id,target:target,capture:capture,context:context)
        }) { [weak self] request,context in
            guard let self else { throw PluginGPUError.cancelled }
            return try await self.providePluginGPUImage(request,capture:capture,context:context)
        }
        let descriptors=page.layers.map { PluginLayerDescriptor(id:$0.id,name:$0.name,parentID:$0.parentID,isRaster:$0.kind == .paint,
            hasMask:$0.hasMask,isLocked:page.isEffectivelyLocked($0.id),z:$0.z,isParallaxEnabled:$0.isParallaxEnabled) }
        let region: PluginRegion?
        if let selection=capture.selection, selection.defaultCoverage == 0, !selection.bounds.isNull, !selection.bounds.isInfinite, !selection.bounds.isEmpty {
            let offset=capture.offsets[id] ?? .zero
            let rect=selection.bounds.offsetBy(dx:-offset.x,dy:-offset.y).integral
            region=try PluginRegion(x:Int(rect.minX),y:Int(rect.minY),width:Int(rect.width),height:Int(rect.height))
        } else { region=nil }
        let pageBounds = try page.boundary.finiteRect.map {
            try PluginRegion(x:Int($0.minX),y:Int($0.minY),width:Int($0.width),height:Int($0.height))
        }
        return (PluginGPUInput(source:source,target:target,layers:descriptors,hasSelection:capture.selection != nil,selectionBounds:region,
            layerOffsets:capture.offsets.mapValues { PluginPoint(x:$0.x,y:$0.y) },parallaxUnitOffset:renderer.pluginParallaxUnitOffset,
            pageBounds:pageBounds),context)
    }

    private func providePluginGPULayerBounds(id: UUID, target: PluginPixelTarget, capture: GPUPluginSourceCapture,
                                            context: PluginGPUContext) async throws -> PluginRegion? {
        try validateGPUPluginSource(capture.source,target:capture.target)
        let bounds = try await renderer.pluginGPULayerBounds(id:id,target:target == .mask ? .mask:.content,context:context)
        try validateGPUPluginSource(capture.source,target:capture.target)
        return bounds
    }

    private func providePluginGPUImage(_ request: PluginGPUImageRequest,capture: GPUPluginSourceCapture,
                                      context: PluginGPUContext) async throws -> PluginGPUImage {
        try validateGPUPluginSource(capture.source,target:capture.target)
        let image: PluginGPUImage
        switch request {
        case .layer(let id,let target,let region):
            image=try await renderer.pluginGPULayer(id:id,target:target == .mask ? .mask:.content,region:region,context:context)
        case .selection(let id,let region):
            guard page.layers.contains(where:{$0.id == id}) else { throw EditorMutationError.invalidOperation }
            image=try renderer.pluginGPUSelection(capture.selection,offset:capture.offsets[id] ?? .zero,region:region,context:context)
        case .selectionTranslated(let offset,let region):
            guard offset.x.isFinite, offset.y.isFinite, abs(offset.x) <= 1_073_741_824, abs(offset.y) <= 1_073_741_824 else { throw EditorMutationError.invalidOperation }
            image=try renderer.pluginGPUSelection(capture.selection,offset:CGPoint(x:offset.x,y:offset.y),region:region,context:context)
        case .composite(let region):
            image=try await renderer.pluginGPUComposite(region:region,context:context)
        }
        try validateGPUPluginSource(capture.source,target:capture.target)
        return image
    }

    func validateGPUPluginSource(_ source: PluginSource,target: PluginPixelTarget) throws {
        guard source.sessionID == pluginSessionID, source.projectID == pluginProjectID,
              source.pageID == page.id, source.layerID == selectedLayerID,
              source.revision == UInt64(historyRevision), target == (selectedEditTarget == .mask ? .mask:.content),
              activeStroke == nil, layerPropertyOriginal == nil, regionTool == nil, freeTransform == nil, !isFilling,
              let primary=selectedLayer, target != .mask || primary.hasMask else { throw EditorMutationError.staleInput }
    }

    func commitGPUPluginResult(_ prepared: PreparedGPUPluginResult,input: PluginGPUInput) throws -> Bool {
        try validateGPUPluginSource(input.source,target:input.target)
        var transaction=prepared.transaction
        transaction.patches=transaction.patches.map { GPUTexturePatch(key:$0.key,before:renderer.gpuVersion(for:$0.key),after:$0.after) }
        let before=transaction.patches.compactMap(\.before)
        defer { Task { await GPUHistoryArchiver.shared.enqueue(before) } }
        return perform(.gpuTransaction(transaction))
    }

}
