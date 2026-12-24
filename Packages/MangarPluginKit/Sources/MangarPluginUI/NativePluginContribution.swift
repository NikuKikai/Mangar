import SwiftUI
import MangarPluginSDK

public enum NativePluginRunPolicy {
    case manual
    /// Refresh a dedicated preview if supplied, or the reusable local result.
    case automaticPreview
}

/// The configuration is a value supplied by the plugin. Type erasure stays
/// inside this package and the host adapter.
@_spi(Host)
public struct PluginConfiguration: Equatable {
    private let value: Any
    private let equals: (Any) -> Bool

    public init<Value: Equatable & Sendable>(_ value: Value) {
        self.value = value
        self.equals = { other in (other as? Value) == value }
    }

    public func value<Value>(as type: Value.Type) -> Value? { value as? Value }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.equals(rhs.value) }
}

@MainActor
public struct NativePluginContribution: Identifiable {
    public let id: String
    public let title: () -> String
    public let runPolicy: NativePluginRunPolicy
    public let scope: (() -> String)?
    public var hasDedicatedPreview: Bool { preview != nil }

    @_spi(Host) public let defaults: PluginConfiguration
    @_spi(Host) public let makeSettings: (Binding<PluginConfiguration>) -> AnyView
    private let generation: (PluginConfiguration) throws -> PluginExecution
    private let preview: ((PluginConfiguration) throws -> any NativeGPUPreviewPlugin)?

    public init<Configuration: Equatable & Sendable>(
        id: String, title: @escaping () -> String, runPolicy: NativePluginRunPolicy = .manual,
        defaults: Configuration, settings: @escaping (Binding<Configuration>) -> AnyView,
        scope: (() -> String)? = nil,
        makePreview: ((Configuration) throws -> any NativeGPUPreviewPlugin)? = nil,
        makeGPUPlugin: @escaping (Configuration) throws -> any NativeGPUImagePlugin
    ) {
        self.init(id: id, title: title, runPolicy: runPolicy, defaults: defaults, settings: settings, scope: scope,
                  preview: makePreview.map { factory in { try factory(Self.configuration($0)) } },
                  generation: { .gpu(try makeGPUPlugin(Self.configuration($0))) })
    }

    public init<Configuration: Equatable & Sendable>(
        id: String, title: @escaping () -> String, runPolicy: NativePluginRunPolicy = .manual,
        defaults: Configuration, settings: @escaping (Binding<Configuration>) -> AnyView,
        scope: (() -> String)? = nil,
        makePlugin: @escaping (Configuration) throws -> any NativeCPUImagePlugin
    ) {
        self.init(id: id, title: title, runPolicy: runPolicy, defaults: defaults, settings: settings, scope: scope,
                  preview: nil, generation: { .cpu(try makePlugin(Self.configuration($0))) })
    }

    private init<Configuration: Equatable & Sendable>(
        id: String, title: @escaping () -> String, runPolicy: NativePluginRunPolicy,
        defaults: Configuration, settings: @escaping (Binding<Configuration>) -> AnyView,
        scope: (() -> String)?,
        preview: ((PluginConfiguration) throws -> any NativeGPUPreviewPlugin)?,
        generation: @escaping (PluginConfiguration) throws -> PluginExecution
    ) {
        self.id = id
        self.title = title
        self.runPolicy = runPolicy
        self.scope = scope
        self.defaults = PluginConfiguration(defaults)
        self.makeSettings = { binding in
            settings(Binding(
                get: { binding.wrappedValue.value(as: Configuration.self) ?? defaults },
                set: { binding.wrappedValue = PluginConfiguration($0) }
            ))
        }
        self.preview = preview
        self.generation = generation
    }

    @_spi(Host)
    public func makeExecution(configuration: PluginConfiguration, previewOnly: Bool) throws -> PluginExecution {
        if previewOnly {
            guard let preview else { throw PluginConfigurationError.missingPreview }
            return .preview(try preview(configuration))
        }
        return try generation(configuration)
    }

    private static func configuration<Value>(_ source: PluginConfiguration) throws -> Value {
        guard let value = source.value(as: Value.self) else { throw PluginConfigurationError.typeMismatch }
        return value
    }
}

@_spi(Host)
public enum PluginExecution: Sendable {
    case cpu(any NativeCPUImagePlugin)
    case gpu(any NativeGPUImagePlugin)
    case preview(any NativeGPUPreviewPlugin)
}

private enum PluginConfigurationError: Error {
    case typeMismatch, missingPreview
}
