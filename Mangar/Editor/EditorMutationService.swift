import Foundation
import UIKit

enum EditorMutationError: LocalizedError {
    case invalidOperation, locked, staleInput, emptyInput, budgetExceeded, unavailable
    var errorDescription: String? {
        switch self {
        case .invalidOperation: L10n.text("plugin.error.invalid")
        case .locked: L10n.text("plugin.error.locked")
        case .staleInput: L10n.text("plugin.error.stale")
        case .emptyInput: L10n.text("plugin.error.empty")
        case .budgetExceeded: L10n.text("plugin.error.budget")
        case .unavailable: L10n.text("plugin.error.unavailable")
        }
    }
}

/// Shared by built-in editing and plugin proposals. Replay bypasses interactive
/// permissions: a historical lock change must not prevent restoring old pixels.
@MainActor
enum EditorMutationService {
    static let historyByteBudget = 128 * 1024 * 1024

    static func validateLayers(_ layers: [LayerRecord], replacing page: PageRecord) throws {
        let ids = Set(layers.map(\.id))
        guard ids.count == layers.count else { throw EditorMutationError.invalidOperation }
        var projected = page
        projected.layers = layers
        for (index, layer) in layers.enumerated() {
            guard !layer.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  layer.opacity.isFinite, (0...1).contains(layer.opacity), (-99...99).contains(layer.z) else {
                throw EditorMutationError.invalidOperation
            }
            if let parent = layer.parentID {
                guard let p = layers.firstIndex(where: { $0.id == parent }), p < index,
                      layers[p].kind == .folder, !projected.isDescendant(parent, of: layer.id),
                      projected.subtreeRange(of: parent)?.contains(index) == true else {
                    throw EditorMutationError.invalidOperation
                }
            }
        }
        for old in page.layers {
            let replacement = layers.first { $0.id == old.id }
            if replacement == nil || replacement?.parentID != old.parentID ||
                (old.hasMask && replacement?.hasMask == false) || replacement?.kind != old.kind {
                guard !page.isEffectivelyLocked(old.id) else { throw EditorMutationError.locked }
            }
            if replacement != nil, page.isEffectivelyLocked(old.id) {
                let common = Set(page.layers.map(\.id)).intersection(ids)
                let before = page.layers.filter { common.contains($0.id) }.map(\.id)
                let after = layers.filter { common.contains($0.id) }.map(\.id)
                let beforeIndex = before.firstIndex(of:old.id)!, afterIndex = after.firstIndex(of:old.id)!
                guard Set(before.prefix(beforeIndex)) == Set(after.prefix(afterIndex)) else { throw EditorMutationError.locked }
            }
        }
        for layer in layers where !page.layers.contains(where: { $0.id == layer.id }) {
            if let parent = layer.parentID, page.layers.contains(where: { $0.id == parent }), page.isEffectivelyLocked(parent) {
                throw EditorMutationError.locked
            }
        }
    }

    static func validateTarget(_ id: UUID, target: LayerEditTarget, page: PageRecord) throws {
        guard let layer = page.layers.first(where: { $0.id == id }),
              target == .mask ? layer.hasMask : layer.kind == .paint else {
            throw EditorMutationError.invalidOperation
        }
        guard !page.isEffectivelyLocked(id) else { throw EditorMutationError.locked }
    }

    static func validate(_ command: EditCommand, page: PageRecord) throws {
        switch command {
        case .gpuTransaction(let transaction):
            guard transaction.beforeLayers == page.layers else { throw EditorMutationError.staleInput }
            try validateLayers(transaction.afterLayers,replacing:page)
            var seen=Set<UUID>()
            let bytes=transaction.versions.reduce(0) { sum,version in seen.insert(version.id).inserted ? sum+version.byteCount:sum }
            guard bytes <= historyByteBudget else { throw EditorMutationError.budgetExceeded }
            var projected=page; projected.layers=transaction.afterLayers
            for patch in transaction.patches where patch.after != nil {
                try validateTarget(patch.key.layerID,target:patch.key.target,page:projected)
            }
        case .rasterTransaction(let transaction):
            try validateLayers(transaction.layers, replacing: page)
            guard transaction.byteCount <= historyByteBudget else { throw EditorMutationError.budgetExceeded }
            var projected = page; projected.layers = transaction.layers
            for patch in transaction.patches { try validateTarget(patch.key.layerID, target: patch.key.target, page: projected) }
        case .replaceLayerStack(let layers): try validateLayers(layers, replacing: page)
        case .stroke(let stroke): try validateTarget(stroke.layerID, target: stroke.target, page: page)
        case .clearLayer(let clear): try validateTarget(clear.layerID, target: clear.target, page: page)
        case .bucketFill(let fill): try validateTarget(fill.layerID, target: fill.target, page: page)
        case .lassoFill(let fill): try validateTarget(fill.layerID, target: fill.target, page: page)
        case .addLayer(let layer, let index):
            guard (0...page.layers.count).contains(index) else { throw EditorMutationError.invalidOperation }
            var layers = page.layers; layers.insert(layer, at: index)
            try validateLayers(layers, replacing: page)
        case .removeLayer(let id):
            guard page.layers.contains(where: { $0.id == id }), !page.layers.contains(where: { $0.parentID == id }) else {
                throw EditorMutationError.invalidOperation
            }
            guard !page.isEffectivelyLocked(id) else { throw EditorMutationError.locked }
        case .moveLayer(let id, let index):
            guard let old = page.layers.firstIndex(where: { $0.id == id }),
                  (0..<page.layers.count).contains(index), !page.isEffectivelyLocked(id) else {
                throw EditorMutationError.invalidOperation
            }
            var layers = page.layers; layers.insert(layers.remove(at: old), at: index)
            try validateLayers(layers, replacing: page)
        case .setVisibility(let id, _), .setLocked(let id, _):
            guard page.layers.contains(where: { $0.id == id }) else { throw EditorMutationError.invalidOperation }
        case .selection, .setPageSurface: break
        }
    }
    static func apply(_ command: EditCommand, page: inout PageRecord, renderer: MetalCanvasRenderer) throws {
        switch command {
        case .gpuTransaction(let transaction):
            try renderer.validateGPUTransaction(transaction,forward:true)
            page.layers=transaction.afterLayers
            renderer.installGPUTransaction(transaction,forward:true)
        case .rasterTransaction(let transaction):
            let prepared = try renderer.prepareRasterTransaction(transaction)
            renderer.installPreparedArchive(prepared, selection: renderer.selection)
            page.layers = transaction.layers
        case .setPageSurface(let surface):
            page.surface = surface.normalized
        case .clearLayer(let clear):
            guard page.layers.contains(where: { $0.id == clear.layerID }) else { return }
            renderer.commitClear(clear)
        case .bucketFill(let fill):
            guard page.layers.contains(where: { $0.id == fill.layerID }) else { return }
            renderer.commitBucketFill(fill)
        case .lassoFill(let fill):
            guard page.layers.contains(where: { $0.id == fill.layerID }) else { return }
            renderer.commitLassoFill(fill)
        case .stroke(let stroke):
            guard page.layers.contains(where: { $0.id == stroke.layerID }) else { return }
            renderer.commit(stroke)
        case .selection(let operation):
            renderer.applySelection(operation)
        case .addLayer(let layer, let index):
            page.layers.insert(layer, at: min(max(0, index), page.layers.count))
        case .removeLayer(let id):
            page.layers.removeAll { $0.id == id }
            renderer.removeTiles(for: id)
        case .moveLayer(let id, let index):
            guard let old = page.layers.firstIndex(where: { $0.id == id }) else { return }
            let layer = page.layers.remove(at: old)
            page.layers.insert(layer, at: min(max(0, index), page.layers.count))
        case .setVisibility(let id, let visible):
            guard let index = page.layers.firstIndex(where: { $0.id == id }) else { return }
            page.layers[index].isVisible = visible
        case .setLocked(let id, let locked):
            guard let index = page.layers.firstIndex(where: { $0.id == id }) else { return }
            page.layers[index].isLocked = locked
        case .replaceLayerStack(let layers):
            let retained = Set(layers.map(\.id))
            for old in page.layers where !retained.contains(old.id) {
                renderer.removeTiles(for: old.id)
            }
            for old in page.layers where old.hasMask && layers.contains(where: { $0.id == old.id && !$0.hasMask }) {
                renderer.removeTiles(for: old.id, target: .mask)
            }
            page.layers = layers
        }
        renderer.page = page
        renderer.view?.setNeedsDisplay()
    }

}
