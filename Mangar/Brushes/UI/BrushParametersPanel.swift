import SwiftUI
import UniformTypeIdentifiers

struct BrushParametersPanel: View {
    @AppStorage(AppLanguage.preferenceKey) private var interfaceLanguage = AppLanguage.system.rawValue
    @Binding var brush: BrushConfiguration
    let brushName: String
    let importTips: ([URL], BrushTipChannel) -> Void
    let reportError: (String) -> Void
    let editDynamics: (BrushParameter) -> Void
    let close: () -> Void
    var maximumContentHeight: CGFloat = 640
    private enum Tab: Int, CaseIterable {
        case basic, tip, scatter, color, texture, wet
        var title: String {
            switch self {
            case .basic: L10n.text("brush.tab.basic")
            case .tip: L10n.text("brush.tab.tip")
            case .scatter: L10n.text("brush.tab.scatter")
            case .color: L10n.text("brush.tab.color")
            case .texture: L10n.text("brush.tab.texture")
            case .wet: L10n.text("brush.tab.wet")
            }
        }
    }
    @State private var selectedTab: Tab = .basic
    @State private var importsGrain = false
    @State private var importsDualTip = false
    @State private var showsBlendModes = false
    private var isInk: Bool { brush.definition.isSolidInk }
    private let labelWidth: CGFloat = 60

    var body: some View {
        let _ = interfaceLanguage
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                Text(L10n.format("%@参数", "\(brushName)")).lineLimit(1).font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 2)
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 10)).compactIconTarget(.panel) }
                    .accessibilityLabel(L10n.text("关闭画笔参数"))
            }.frame(height: 20)
            HStack(spacing: 2) {
                ForEach(Tab.allCases, id: \.self) { tab in
                    Button { selectedTab = tab } label: {
                        Text(tab.title)
                            .font(.system(size: 10, weight: selectedTab == tab ? .semibold : .regular))
                            .foregroundStyle(selectedTab == tab ? Color.primary : Color.secondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 20)
                            .background(selectedTab == tab ? Color.accentColor.opacity(0.35) : Color.black.opacity(0.22))
                    }
                }
            }
            ScrollView {
                controls
                    .padding(.trailing, 10)
            }.frame(height: min(maximumContentHeight, contentHeight))
                .scrollBounceBehavior(.basedOnSize)

        }
        .buttonStyle(ImmediateButtonStyle())
        .padding(8).frame(width: 312)
        .background(Color(red: 0.17, green: 0.18, blue: 0.19))
        .overlay(Rectangle().stroke(Color.gray.opacity(0.7), lineWidth: 1))
        .shadow(color: .black.opacity(0.6), radius: 6, x: 2, y: 3)
    }

    private var contentHeight: CGFloat { 360 }
    @ViewBuilder
    private var controls: some View {
        switch selectedTab {
        case .basic:
            VStack(alignment: .leading, spacing: 4) {
                row(L10n.text("笔刷大小"), value: $brush.size, range: 1...2000, parameter: .size)
                row(L10n.text("不透明度"), value: $brush.opacity, range: 0...1, parameter: .opacity)
                row(isInk ? L10n.text("出墨量") : L10n.text("流量"), value: $brush.flow, range: 0...1, parameter: .flow)
                row(L10n.text("间距"), value: $brush.spacing, range: 0.025...1, parameter: .spacing)
                Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.vertical, 2)
                row(L10n.text("brush.stabilization"), value: $brush.stabilizationValue, range: 0...1)
                row(L10n.text("brush.post_smoothing"), value: $brush.postSmoothingValue, range: 0...1)
                row(L10n.text("brush.taper.start"), value: ext(\.taperStart), range: 0...1)
                row(L10n.text("brush.taper.end"), value: ext(\.taperEnd), range: 0...1)
                if brush.extendedSettings.taperStart > 0 || brush.extendedSettings.taperEnd > 0 {
                    row(L10n.text("brush.taper.min_size"), value: ext(\.taperMinSize), range: 0...1)
                }
                Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.vertical, 2)
                HStack(spacing: 3) {
                    label(L10n.text("brush.blend_mode"))
                    Button { showsBlendModes.toggle() } label: {
                        HStack(spacing: 3) {
                            Text(brush.blendModeValue.title).lineLimit(1)
                            Spacer(minLength: 2)
                            Image(systemName: showsBlendModes ? "chevron.up" : "chevron.down").font(.system(size: 8))
                        }
                        .font(.system(size: 10))
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity).frame(height: 18)
                        .background(showsBlendModes ? Color.accentColor.opacity(0.35) : Color.black.opacity(0.22))
                    }
                    .overlay(alignment: .topLeading) {
                        if showsBlendModes {
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 2), GridItem(.flexible(), spacing: 2)], spacing: 2) {
                                ForEach(LayerBlendMode.allCases, id: \.self) { mode in
                                    Button {
                                        brush.blendModeValue = mode
                                        showsBlendModes = false
                                    } label: {
                                        Text(mode.title)
                                            .font(.system(size: 10))
                                            .lineLimit(1)
                                            .frame(maxWidth: .infinity).frame(height: 18)
                                            .background(brush.blendModeValue == mode ? Color.accentColor.opacity(0.5) : Color.black.opacity(0.35))
                                    }
                                }
                            }
                            .padding(4)
                            .background(Color(red: 0.14, green: 0.15, blue: 0.16))
                            .overlay(Rectangle().stroke(Color.gray.opacity(0.75), lineWidth: 1))
                            .shadow(color: .black.opacity(0.65), radius: 5, x: 0, y: 3)
                            .offset(y: 20)
                        }
                    }
                }
                .frame(height: 18)
                .zIndex(showsBlendModes ? 20 : 0)
                choices(L10n.text("brush.aa"), values: BrushAntiAliasing.allCases, selection: ext(\.antiAliasing), name: { $0.name })
            }
        case .scatter:
            VStack(alignment: .leading, spacing: 4) {
                row(L10n.text("大小抖动"), value: $brush.sizeJitter, range: 0...1)
                row(isInk ? L10n.text("出墨抖动") : L10n.text("流量抖动"), value: $brush.opacityJitter, range: 0...1)
                row(L10n.text("位置抖动"), value: $brush.positionJitter, range: 0...1)
                Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.vertical, 2)
                row(L10n.text("brush.scatter.angle"), value: ext(\.angleJitter), range: 0...1)
                row(L10n.text("brush.scatter.radius"), value: ext(\.scatterRadius), range: 0...2, parameter: .scatter)
                row(L10n.text("brush.scatter.count"), value: Binding(
                    get: { Double(brush.extendedSettings.scatterCount) },
                    set: { brush.extendedSettings.scatterCount = max(1, min(8, Int($0.rounded()))) }
                ), range: 1...8)
                HStack(spacing: 3) {
                    label(L10n.text("brush.scatter.flip"))
                    Button { brush.extendedSettings.flipXRandom.toggle() } label: {
                        Label(L10n.text("brush.scatter.flip_x"), systemImage: brush.extendedSettings.flipXRandom ? "checkmark.square.fill" : "square")
                            .font(.system(size: 10)).foregroundStyle(brush.extendedSettings.flipXRandom ? Color.accentColor : .white.opacity(0.72))
                            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 16)
                    }
                    Button { brush.extendedSettings.flipYRandom.toggle() } label: {
                        Label(L10n.text("brush.scatter.flip_y"), systemImage: brush.extendedSettings.flipYRandom ? "checkmark.square.fill" : "square")
                            .font(.system(size: 10)).foregroundStyle(brush.extendedSettings.flipYRandom ? Color.accentColor : .white.opacity(0.72))
                            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 16)
                    }
                }.frame(height: 18)
            }
        case .color:
            VStack(alignment: .leading, spacing: 4) {
                row(L10n.text("brush.jitter.hue"), value: $brush.hueJitterValue, range: 0...1)
                row(L10n.text("brush.jitter.saturation"), value: $brush.saturationJitterValue, range: 0...1)
                row(L10n.text("brush.jitter.brightness"), value: $brush.brightnessJitterValue, range: 0...1)
                Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.vertical, 2)
                HStack(spacing: 3) {
                    label(L10n.text("brush.color.per_stroke"))
                    Button { brush.extendedSettings.colorJitterPerStroke.toggle() } label: {
                        Label(L10n.text("brush.color.per_stroke_label"), systemImage: brush.extendedSettings.colorJitterPerStroke ? "checkmark.square.fill" : "square")
                            .font(.system(size: 10)).foregroundStyle(brush.extendedSettings.colorJitterPerStroke ? Color.accentColor : .white.opacity(0.72))
                            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 16)
                    }
                }.frame(height: 18)
                row(L10n.text("brush.color.secondary_mix"), value: ext(\.secondaryColorMix), range: 0...1, parameter: .colorMix)
            }
        case .tip:
            VStack(alignment: .leading, spacing: 4) {
                choices(L10n.text("着墨方式"), values: BrushDeposition.allCases,
                        selection: rendering(\.deposition), name: { $0.name })
                HStack(spacing: 3) {
                    label(L10n.text("二值化"))
                    Button { brush.renderingSettings.binary.toggle() } label: {
                        Label(L10n.text("笔尖边缘"), systemImage: brush.renderingSettings.binary ? "checkmark.square.fill" : "square")
                            .font(.system(size: 10))
                            .foregroundStyle(brush.renderingSettings.binary ? Color.accentColor : .white.opacity(0.72))
                            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 16)
                    }
                }.frame(height: 18)
                row(L10n.text("硬度"), value: tip(\.hardness), range: 0...1)
                    .disabled(brush.renderingSettings.binary || !brush.stampSettings.assetIDs.isEmpty)
                    .opacity(brush.renderingSettings.binary || !brush.stampSettings.assetIDs.isEmpty ? 0.4 : 1)
                row(L10n.text("纸纹"), value: tip(\.grain), range: 0...1)
                Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.vertical, 2)
                BrushTipMaterialsSection(brush: $brush, importTips: importTips, reportError: reportError)
                row(L10n.text("宽高比例"), value: stamp(\.aspect), range: 0.1...4, parameter: .aspect)
                row(L10n.text("笔尖角度"), value: stamp(\.angle), range: -180...180, parameter: .angle)
                choices(L10n.text("旋转参考"), values: BrushTipRotation.allCases, selection: stamp(\.rotation), name: { $0.name })
                choices(L10n.text("素材选择"), values: BrushTipSequence.allCases, selection: stamp(\.sequence), name: { $0.name })
                    .disabled(brush.stampSettings.assetIDs.count < 2)
                row(L10n.text("倾斜形状"), value: tip(\.tiltElongation), range: 0...2)
                row(L10n.text("持续出墨"), value: tip(\.timeRate), range: 0...240)
                row(L10n.text("停留扩墨"), value: tip(\.pooling), range: 0...1)
                choices(L10n.text("累积模式"), values: BrushAccumulation.allCases,
                        selection: rendering(\.accumulation), name: { $0.name })
            }
        case .texture:
            VStack(alignment: .leading, spacing: 4) {
                row(L10n.text("纸纹"), value: tip(\.grain), range: 0...1)
                HStack(spacing: 3) {
                    label(L10n.text("brush.grain.image"))
                    Button(L10n.text("brush.asset.import")) { importsGrain = true }
                        .font(.system(size: 10)).frame(maxWidth: .infinity).frame(height: 18).background(Color.black.opacity(0.22))
                    if brush.extendedSettings.grainAssetID != nil {
                        Button(L10n.text("brush.asset.clear")) { brush.extendedSettings.grainAssetID = nil }
                            .font(.system(size: 10)).frame(width: 44, height: 18).background(Color.black.opacity(0.22))
                    }
                }.frame(height: 18)
                if brush.extendedSettings.grainAssetID != nil {
                    row(L10n.text("brush.grain.scale"), value: ext(\.grainScale), range: 0.1...4)
                    row(L10n.text("brush.grain.rotation"), value: ext(\.grainRotation), range: -180...180)
                    row(L10n.text("brush.grain.contrast"), value: ext(\.grainContrast), range: 0...2)
                    row(L10n.text("brush.grain.brightness"), value: ext(\.grainBrightness), range: -1...1)
                    HStack(spacing: 3) {
                        label(L10n.text("brush.grain.follow"))
                        Button { brush.extendedSettings.grainFollowTip.toggle() } label: {
                            Label(L10n.text("brush.grain.follow_tip"), systemImage: brush.extendedSettings.grainFollowTip ? "checkmark.square.fill" : "square")
                                .font(.system(size: 10)).foregroundStyle(brush.extendedSettings.grainFollowTip ? Color.accentColor : .white.opacity(0.72))
                                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 16)
                        }
                    }.frame(height: 18)
                }
                Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.vertical, 2)
                HStack(spacing: 3) {
                    label(L10n.text("brush.dual.title"))
                    Button(L10n.text("brush.asset.import")) { importsDualTip = true }
                        .font(.system(size: 10)).frame(maxWidth: .infinity).frame(height: 18).background(Color.black.opacity(0.22))
                    if brush.extendedSettings.dualTipAssetID != nil {
                        Button(L10n.text("brush.asset.clear")) { brush.extendedSettings.dualTipAssetID = nil }
                            .font(.system(size: 10)).frame(width: 44, height: 18).background(Color.black.opacity(0.22))
                    }
                }.frame(height: 18)
                if brush.extendedSettings.dualTipAssetID != nil {
                    row(L10n.text("brush.dual.scale"), value: ext(\.dualScale), range: 0.2...3)
                }
                Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.vertical, 2)
                row(L10n.text("brush.effect.water_edge"), value: ext(\.waterEdgeStrength), range: 0...1)
                row(L10n.text("brush.effect.border"), value: ext(\.borderWidth), range: 0...1)
            }
            .fileImporter(isPresented: $importsGrain, allowedContentTypes: [.image]) { result in
                importSingleAsset(result) { brush.extendedSettings.grainAssetID = $0 }
            }
            .fileImporter(isPresented: $importsDualTip, allowedContentTypes: [.image]) { result in
                importSingleAsset(result) { brush.extendedSettings.dualTipAssetID = $0 }
            }
        case .wet:
            VStack(alignment: .leading, spacing: 4) {
                choices(L10n.text("媒介"), values: BrushMedium.allCases, selection: wet(\.medium), name: { $0.name })
                if brush.wetSettings.medium != .dry {
                    row(L10n.text("拾色量"), value: wet(\.pickup), range: 0...1)
                    row(L10n.text("混色强度"), value: wet(\.mixing), range: 0...1)
                    row(L10n.text("颜料量"), value: wet(\.load), range: 0...1)
                    row(L10n.text("携色距离"), value: wet(\.persistence), range: 0...1)
                    if brush.wetSettings.medium == .watercolor {
                        row(L10n.text("含水量"), value: wet(\.dilution), range: 0...1)
                        row(L10n.text("颗粒强度"), value: wet(\.granulation), range: 0...1)
                        row(L10n.text("边缘积色"), value: wet(\.edgeDarkening), range: 0...1)
                    }
                    Text(L10n.text("拾取当前图层；颜料量为 0 时仅携色。"))
                        .font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
        }
    }
    private func wet<Value>(_ key: WritableKeyPath<BrushWetSettings, Value>) -> Binding<Value> {
        Binding(get: { brush.wetSettings[keyPath: key] }, set: { brush.wetSettings[keyPath: key] = $0 })
    }
    private func ext<Value>(_ key: WritableKeyPath<BrushExtendedSettings, Value>) -> Binding<Value> {
        Binding(get: { brush.extendedSettings[keyPath: key] }, set: { brush.extendedSettings[keyPath: key] = $0 })
    }
    private func importSingleAsset(_ result: Result<URL, Error>, assign: (String) -> Void) {
        switch result {
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let asset = try BrushTipImporter.load(url, channel: .alpha)
                try BrushResourceStore.shared.store(asset)
                assign(asset.id)
            } catch { reportError(error.localizedDescription) }
        case .failure(let error): reportError(error.localizedDescription)
        }
    }
    private func stamp<Value>(_ key: WritableKeyPath<BrushStampSettings, Value>) -> Binding<Value> {
        Binding(get: { brush.stampSettings[keyPath: key] }, set: { brush.stampSettings[keyPath: key] = $0 })
    }
    private func rendering<Value>(_ key: WritableKeyPath<BrushRenderingSettings, Value>) -> Binding<Value> {
        Binding(get: { brush.renderingSettings[keyPath: key] },
                set: { brush.renderingSettings[keyPath: key] = $0 })
    }
    private func choices<Value: Hashable>(_ title: String, values: [Value],
                                         selection: Binding<Value>, name: @escaping (Value) -> String) -> some View {
        HStack(spacing: 3) {
            label(title)
            HStack(spacing: 2) {
                ForEach(values, id: \.self) { value in
                    Button { selection.wrappedValue = value } label: {
                        Text(name(value)).font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity).frame(height: 16)
                            .background(selection.wrappedValue == value ? Color.accentColor.opacity(0.4) : Color.black.opacity(0.2))
                    }
                }
            }
        }.frame(height: 18)
    }
    private func tip(_ key: WritableKeyPath<BrushTipSettings, Double>) -> Binding<Double> {
        Binding(get: { brush.tipSettings[keyPath: key] }, set: { brush.tipSettings[keyPath: key] = $0 })
    }
    private func label(_ title: String) -> some View {
        Text(title).font(.system(size: 10)).foregroundStyle(.white.opacity(0.72))
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(width: labelWidth, alignment: .leading)
    }
    private func row(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                     parameter: BrushParameter? = nil) -> some View {
        HStack(spacing: 3) {
            label(title)
            FlatSlider(value: value, range: range, logarithmic: parameter == .size)
            Text(parameter == .size ? "\(Int(value.wrappedValue.rounded()))" :
                value.wrappedValue.formatted(.number.precision(.fractionLength(range.upperBound > 5 ? 0 : 2))))
                .font(.system(size: 10, design: .monospaced)).frame(width: 34, alignment: .trailing)
            if let parameter {
                let enabled = brush.resolvedDynamics[parameter].isEnabled
                Button { editDynamics(parameter) } label: {
                    Image(systemName: "waveform.path").font(.system(size: 11))
                        .foregroundStyle(enabled ? Color.accentColor : .white.opacity(0.55))
                        .compactIconTarget(.panel)
                        .background(enabled ? Color.accentColor.opacity(0.18) : .clear)
                }
                .accessibilityLabel(L10n.format("%@动态曲线", "\(title)"))
                .accessibilityValue(enabled ? L10n.text("已启用") : L10n.text("未启用"))
            } else { Color.clear.compactIconTarget(.panel) }
        }.frame(height: 18)
    }
}
