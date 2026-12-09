import SwiftUI
import MangarPluginSDK
import GrayscalePlugin

/// Composition-root registration. Each provider supplies its own native view;
/// image computation is defined by the independent SDK, not a workflow DSL.
struct NativePluginRegistration: Identifiable {
    let id: String
    let title: () -> String
    let defaults: [String: Double]
    let settings: (Binding<[String: Double]>) -> AnyView
    let makeCPUPlugin: (@Sendable ([String:Double]) throws -> any NativeImagePlugin)?
    let makeGPUPlugin: (@Sendable ([String:Double]) throws -> any NativeGPUImagePlugin)?
    init(id: String,title: @escaping () -> String,defaults: [String:Double],
         settings: @escaping (Binding<[String:Double]>) -> AnyView,
         makePlugin: @escaping @Sendable ([String:Double]) throws -> any NativeImagePlugin) {
        self.id=id; self.title=title; self.defaults=defaults; self.settings=settings
        self.makeCPUPlugin=makePlugin; self.makeGPUPlugin=nil
    }
    init(id: String,title: @escaping () -> String,defaults: [String:Double],
         settings: @escaping (Binding<[String:Double]>) -> AnyView,
         makeGPUPlugin: @escaping @Sendable ([String:Double]) throws -> any NativeGPUImagePlugin) {
        self.id=id; self.title=title; self.defaults=defaults; self.settings=settings
        self.makeCPUPlugin=nil; self.makeGPUPlugin=makeGPUPlugin
    }
}

enum NativePluginRegistry {
    static let bundled: [NativePluginRegistration] = [
        NativePluginRegistration(
            id: "org.mangar.examples.grayscale", title: { L10n.text("plugin.grayscale") },
            defaults: ["strength": 1], settings: { values in
                AnyView(VStack(alignment:.leading,spacing:6) {
                    Text(L10n.text("plugin.strength"))
                    Slider(value: Binding(get: { values.wrappedValue["strength"] ?? 1 },
                                          set: { values.wrappedValue["strength"] = $0 }), in:0...1)
                })
            }, makeGPUPlugin: { try GrayscalePlugin(strength:$0["strength"] ?? 1) })
    ]
}
