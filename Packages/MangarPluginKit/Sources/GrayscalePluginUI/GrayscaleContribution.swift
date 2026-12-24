import SwiftUI
import MangarPluginUI
import GrayscalePlugin

public struct GrayscalePluginSettings: Equatable, Sendable {
    public var strength: Double

    public init(strength: Double = 1) { self.strength = strength }
}

@MainActor
public func grayscaleContribution(
    title: @escaping () -> String,
    strengthTitle: @escaping () -> String,
    scope: @escaping () -> String
) -> NativePluginContribution {
    NativePluginContribution(
        id: "org.mangar.examples.grayscale",
        title: title,
        runPolicy: .automaticPreview,
        defaults: GrayscalePluginSettings(),
        settings: { values in
            AnyView(VStack(alignment: .leading, spacing: 6) {
                Text(strengthTitle())
                Slider(value: values.strength, in: 0...1)
            })
        },
        scope: scope,
        makeGPUPlugin: { try GrayscalePlugin(strength: $0.strength) }
    )
}
