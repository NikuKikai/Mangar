import SwiftUI
import UIKit
import MangarPluginSDK
import MangarPluginUI

struct NativePluginPanel: View {
    @ObservedObject var controller: NativePluginController
    var body: some View {
        if controller.isPresented {
            VStack {
                HStack {
                    Spacer(minLength:0)
                    VStack(alignment:.leading,spacing:12) {
                        HStack {
                            Text(L10n.text("plugin.title")).font(.headline)
                            Spacer()
                            Button { controller.close() } label: { Image(systemName:"xmark").compactIconTarget() }
                                .accessibilityLabel(L10n.text("plugin.close"))
                        }
                        Picker(L10n.text("plugin.title"),selection:Binding(get:{ controller.selectedID },set:{ controller.select($0) })) {
                            ForEach(controller.registrations) { entry in Text(entry.title()).tag(entry.id) }
                        }
                        .disabled(controller.isRunning)
                        controller.settingsView()
                            .id(controller.selectedID)
                            .disabled(controller.isCommitting)
                        if let scope = controller.registration.scope {
                            Text(scope()).font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            preview(controller.inputPreview,gpu:controller.inputGPUPreview,title:L10n.text("plugin.before"))
                            preview(controller.outputPreview,gpu:controller.outputGPUPreview,title:L10n.text("plugin.after"))
                        }
                        if controller.isRunning {
                            if controller.isCommitting {
                                HStack { ProgressView(); Text(L10n.text("plugin.applying")) }
                            } else { ProgressView(value:controller.progress) }
                        }
                        if let error = controller.error { Text(error).font(.caption).foregroundStyle(.orange) }
                        HStack {
                            if controller.registration.hasDedicatedPreview {
                                Button(L10n.text("plugin.run")) { controller.runPreview() }.disabled(controller.isRunning)
                            }
                            Button(controller.registration.runPolicy == .manual || controller.registration.hasDedicatedPreview ? L10n.text("plugin.generate") : L10n.text("plugin.run")) { controller.run() }.disabled(controller.isRunning)
                            Spacer()
                            if controller.isRunning { Button(L10n.text("plugin.cancel")) { controller.cancel() } }
                            Button(L10n.text("plugin.accept")) { controller.accept() }.disabled(!controller.canAccept)
                        }
                    }
                    .padding(14).frame(width:340)
                    .background(Color(red:0.15,green:0.16,blue:0.17))
                    .overlay(Rectangle().stroke(.white.opacity(0.25),lineWidth:1))
                    .padding(8)
                }
                Spacer(minLength:0)
            }
            .font(.system(size:12))
            .buttonStyle(ImmediateButtonStyle())
            .immediateUI()
        }
    }

    private func preview(_ image: UIImage?,gpu: PluginGPUImage?,title: String) -> some View {
        VStack(spacing:4) {
            Text(title).foregroundStyle(.secondary)
            ZStack {
                Color.gray.opacity(0.2)
                if let gpu { PluginGPUPreview(image:gpu,onFailure:controller.previewFailed) }
                else if let image { Image(uiImage:image).resizable().interpolation(.medium).scaledToFit() }
                else {
                    Text(controller.isRunning ? L10n.text("plugin.preview.processing") : L10n.text("plugin.preview.waiting"))
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(6)
                }
            }.frame(height:130).clipped()
        }.frame(maxWidth:.infinity)
    }
}
