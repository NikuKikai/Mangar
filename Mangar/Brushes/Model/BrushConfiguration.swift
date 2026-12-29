import Foundation

enum BrushPresetID: String, Codable, CaseIterable {
    case pencil, gPen, technicalPen, binaryPen, oilFlat, watercolorWash
    static let watercolorPresets: [Self] = [.watercolorWash]
    static let oilPresets: [Self] = [.oilFlat]
    static let inkPresets: [Self] = [.gPen, .technicalPen, .binaryPen]
    var icon: String {
        switch self {
        case .pencil: "pencil"
        case .gPen: "fountainpen.tip"
        case .technicalPen: "pencil.tip"
        case .binaryPen: "square.fill"
        case .oilFlat: "paintbrush.fill"
        case .watercolorWash: "paintbrush.pointed.fill"
        }
    }
    var name: String {
        switch self {
        case .pencil: L10n.text("铅笔")
        case .gPen: L10n.text("G 笔")
        case .technicalPen: L10n.text("针管笔")
        case .binaryPen: L10n.text("二值笔")
        case .oilFlat: L10n.text("平头油画笔")
        case .watercolorWash: L10n.text("水彩洗染笔")
        }
    }
}

enum BrushAccumulation: UInt32, Codable, CaseIterable {
    case flat, flow, buildUp
    var name: String {
        switch self {
        case .flat: L10n.text("平涂")
        case .flow: L10n.text("流量")
        case .buildUp: L10n.text("叠加")
        }
    }
}

enum BrushAntiAliasing: UInt32, Codable, CaseIterable {
    case none, weak, medium, strong
    var name: String {
        switch self {
        case .none: L10n.text("brush.aa.none")
        case .weak: L10n.text("brush.aa.weak")
        case .medium: L10n.text("brush.aa.medium")
        case .strong: L10n.text("brush.aa.strong")
        }
    }
}

struct BrushExtendedSettings: Codable, Equatable {
    var angleJitter: Double = 0
    var flipXRandom: Bool = false
    var flipYRandom: Bool = false
    var scatterCount: Int = 1
    var scatterRadius: Double = 0
    var taperStart: Double = 0
    var taperEnd: Double = 0
    var taperMinSize: Double = 0.05
    var colorJitterPerStroke: Bool = false
    var secondaryColorMix: Double = 0
    var secondaryRed: Double = 1
    var secondaryGreen: Double = 1
    var secondaryBlue: Double = 1
    var antiAliasing: BrushAntiAliasing = .medium
    var grainAssetID: String? = nil
    var grainScale: Double = 1
    var grainRotation: Double = 0
    var grainContrast: Double = 1
    var grainBrightness: Double = 0
    var grainBlendMode: UInt32 = 0
    var grainFollowTip: Bool = false
    var dualTipAssetID: String? = nil
    var dualScale: Double = 1
    var dualBlendMode: UInt32 = 0
    var waterEdgeStrength: Double = 0
    var borderWidth: Double = 0

    var validated: Self {
        var r = self
        func clamp(_ v: Double, _ lo: Double, _ hi: Double, _ fb: Double) -> Double {
            v.isFinite ? min(hi, max(lo, v)) : fb
        }
        r.angleJitter = clamp(angleJitter, 0, 1, 0)
        r.scatterCount = min(8, max(1, scatterCount))
        r.scatterRadius = clamp(scatterRadius, 0, 2, 0)
        r.taperStart = clamp(taperStart, 0, 1, 0)
        r.taperEnd = clamp(taperEnd, 0, 1, 0)
        r.taperMinSize = clamp(taperMinSize, 0, 1, 0.05)
        r.secondaryColorMix = clamp(secondaryColorMix, 0, 1, 0)
        r.secondaryRed = clamp(secondaryRed, 0, 1, 1)
        r.secondaryGreen = clamp(secondaryGreen, 0, 1, 1)
        r.secondaryBlue = clamp(secondaryBlue, 0, 1, 1)
        r.grainScale = clamp(grainScale, 0.1, 4, 1)
        r.grainRotation = clamp(grainRotation, -180, 180, 0)
        r.grainContrast = clamp(grainContrast, 0, 2, 1)
        r.grainBrightness = clamp(grainBrightness, -1, 1, 0)
        r.grainBlendMode = min(2, grainBlendMode)
        r.dualScale = clamp(dualScale, 0.2, 3, 1)
        r.dualBlendMode = min(2, dualBlendMode)
        r.waterEdgeStrength = clamp(waterEdgeStrength, 0, 1, 0)
        r.borderWidth = clamp(borderWidth, 0, 1, 0)
        return r
    }
}

struct BrushConfiguration: Codable, Equatable {
    var preset: BrushPresetID = .gPen
    var size: Double = 12
    var opacity: Double = 1
    var flow: Double = 1
    var spacing: Double = 0.12
    var sizeJitter: Double = 0
    var opacityJitter: Double = 0
    var positionJitter: Double = 0
    var accumulation: BrushAccumulation = .flat
    var red: Double = 0.08
    var green: Double = 0.08
    var blue: Double = 0.09
    // Missing fields in existing app settings resolve to each preset's established behavior.
    var dynamics: BrushDynamics? = nil
    var tip: BrushTipSettings? = nil
    var rendering: BrushRenderingSettings? = nil
    var resourceID: UUID? = nil
    var stamp: BrushStampSettings? = nil
    var wet: BrushWetSettings? = nil
    var stabilization: Double? = nil
    var postSmoothing: Double? = nil
    var blendMode: LayerBlendMode? = nil
    var hueJitter: Double? = nil
    var saturationJitter: Double? = nil
    var brightnessJitter: Double? = nil
    var extended: BrushExtendedSettings? = nil
    var extendedSettings: BrushExtendedSettings {
        get { (extended ?? BrushExtendedSettings()).validated }
        set { extended = newValue.validated }
    }
    var stabilizationValue: Double {
        get { min(max(stabilization ?? 0, 0), 1) }
        set { stabilization = min(max(newValue, 0), 1) }
    }
    var postSmoothingValue: Double {
        get { min(max(postSmoothing ?? 0, 0), 1) }
        set { postSmoothing = min(max(newValue, 0), 1) }
    }
    var blendModeValue: LayerBlendMode {
        get { blendMode ?? .normal }
        set { blendMode = newValue }
    }
    var hueJitterValue: Double {
        get { min(max(hueJitter ?? 0, 0), 1) }
        set { hueJitter = min(max(newValue, 0), 1) }
    }
    var saturationJitterValue: Double {
        get { min(max(saturationJitter ?? 0, 0), 1) }
        set { saturationJitter = min(max(newValue, 0), 1) }
    }
    var brightnessJitterValue: Double {
        get { min(max(brightnessJitter ?? 0, 0), 1) }
        set { brightnessJitter = min(max(newValue, 0), 1) }
    }
    var wetSettings: BrushWetSettings {
        get { (wet ?? MangaBrushes.wet(preset)).validated }
        set { wet = newValue.validated }
    }
    var stampSettings: BrushStampSettings {
        get { (stamp ?? MangaBrushes.stamp(preset)).validated }
        set { stamp = newValue.validated }
    }

    var renderingSettings: BrushRenderingSettings {
        get {
            if let rendering { return rendering }
            let defaults = MangaBrushes.definition(preset)
            // Preserve the effective behavior of settings saved before rendering was editable.
            return BrushRenderingSettings(deposition: defaults.deposition, binary: defaults.binary,
                                          accumulation: defaults.isSolidInk ? .flat : accumulation)
        }
        set { rendering = newValue }
    }

    var resolvedDynamics: BrushDynamics {
        get { (dynamics ?? MangaBrushes.dynamics(preset)).validated }
        set { dynamics = newValue.validated }
    }
    var tipSettings: BrushTipSettings {
        get { (tip ?? MangaBrushes.definition(preset).tip).validated }
        set { tip = newValue.validated }
    }
    var definition: BrushDefinition {
        var value = MangaBrushes.definition(preset)
        value.tip = tipSettings
        value.deposition = renderingSettings.deposition
        value.binary = renderingSettings.binary
        return value
    }
    func radius(pressure: Double, altitude: Double = .pi / 2, speed: Double = 0) -> Double {
        let d = resolvedDynamics
        let amount = flow * d.flow.value(pressure: pressure, speed: speed, altitude: altitude)
        return size * d.size.value(pressure: pressure, speed: speed, altitude: altitude) *
            definition.inkSize(flow: amount) / 2
    }

    var validated: Self {
        var result = self
        func clamp(_ v: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            v.isFinite ? min(range.upperBound, max(range.lowerBound, v)) : fallback
        }
        result.size = clamp(size, 1...2000, 12)
        result.spacing = clamp(spacing, 0.025...1, 0.12)
        result.opacity = clamp(opacity, 0...1, 1)
        result.flow = clamp(flow, 0...1, 1)
        result.sizeJitter = clamp(sizeJitter, 0...1, 0)
        result.opacityJitter = clamp(opacityJitter, 0...1, 0)
        result.positionJitter = clamp(positionJitter, 0...1, 0)
        result.red = clamp(red, 0...1, 0)
        result.green = clamp(green, 0...1, 0)
        result.blue = clamp(blue, 0...1, 0)
        result.dynamics = dynamics?.validated
        result.tip = tip?.validated
        result.stamp = stamp?.validated
        result.wet = wet?.validated
        return result
    }

    mutating func select(_ preset: BrushPresetID, from defaults: UserDefaults = .standard) {
        guard preset != self.preset || resourceID != nil else { return }
        // Store before switching too, so callers need not depend on a UI observer's timing.
        AppToolPreferences.saveBrush(self, to: defaults)
        self = AppToolPreferences.loadBrush(preset: preset, from: defaults)
        AppToolPreferences.saveBrush(self, to: defaults)
    }
}
