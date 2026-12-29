import SwiftUI
import UniformTypeIdentifiers

/// Inline controls for the current brush's tip images.
struct BrushTipMaterialsSection: View {
    @AppStorage(AppLanguage.preferenceKey) private var interfaceLanguage = AppLanguage.system.rawValue
    @Binding var brush: BrushConfiguration
    let importTips: ([URL], BrushTipChannel) -> Void
    let reportError: (String) -> Void
    @State private var importsTips = false
    @State private var channel: BrushTipChannel = .alpha

    var body: some View {
        let _ = interfaceLanguage
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(L10n.format("笔尖素材 · %@/16", "\(brush.stampSettings.assetIDs.count)"))
                Spacer()
                Button(L10n.text("圆尖")) { brush.stampSettings.assetIDs = [] }
            }.frame(height: 18)
            HStack(spacing: 3) {
                Text(L10n.text("导入通道")).foregroundStyle(.secondary)
                ForEach(BrushTipChannel.allCases, id: \.self) { item in
                    Button { channel = item } label: {
                        Text(item.name).frame(maxWidth: .infinity).frame(height: 18)
                            .background(channel == item ? Color.accentColor.opacity(0.35) : Color.black.opacity(0.2))
                    }
                }
                Button { importsTips = true } label: { Image(systemName: "plus").compactIconTarget(.panel) }
                    .disabled(brush.stampSettings.assetIDs.count >= 16)
            }
            if !brush.stampSettings.assetIDs.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    let assets = (try? BrushResourceStore.shared.assets(for: brush)) ?? []
                    ForEach(Array(assets.enumerated()), id: \.offset) { index, asset in
                        VStack(spacing: 2) {
                            tipPreview(asset).frame(width: 50, height: 38).background(.black.opacity(0.3))
                            HStack(spacing: 0) {
                                Button { moveTip(index) } label: { Image(systemName: "chevron.left").compactIconTarget(.panel) }
                                    .disabled(index == 0)
                                Text("\(index + 1)").frame(width: 14)
                                Button { brush.stampSettings.assetIDs.remove(at: index) } label: {
                                    Image(systemName: "xmark").compactIconTarget(.panel)
                                }
                            }
                        }
                    }
                }
            }.frame(height: 60)
            }
            Text(L10n.text("图片保留原比例；大小以最长边计。硬度仅用于圆尖。"))
                .font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .font(.system(size: 10))
        .fileImporter(isPresented: $importsTips, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): importTips(urls, channel)
            case .failure(let error): reportError(error.localizedDescription)
            }
        }
    }
    private func moveTip(_ index: Int) {
        guard index > 0 else { return }
        brush.stampSettings.assetIDs.swapAt(index, index - 1)
    }
    @ViewBuilder private func tipPreview(_ asset: BrushTipAsset) -> some View {
        if let rgba = asset.colorRGBA,
           let provider = CGDataProvider(data: rgba as CFData),
           let image = CGImage(width: asset.width, height: asset.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: asset.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            Image(decorative: image, scale: 1).resizable().scaledToFit().padding(2)
        } else if let provider = CGDataProvider(data: asset.coverage as CFData),
           let image = CGImage(width: asset.width, height: asset.height, bitsPerComponent: 8, bitsPerPixel: 8,
                bytesPerRow: asset.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            Image(decorative: image, scale: 1).resizable().scaledToFit().padding(2)
        }
    }
}
