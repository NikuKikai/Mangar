import MangarPluginUI
import GrayscalePluginUI

enum NativePluginRegistry {
    static let bundled: [NativePluginContribution] = [
        grayscaleContribution(
            title: { L10n.text("plugin.grayscale") },
            strengthTitle: { L10n.text("plugin.strength") },
            scope: { L10n.text("plugin.scope") }
        )
    ]
}
