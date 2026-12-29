import SwiftUI

/// Independent dockable Drawing Guide panel.
/// - Top row: `+` slide-out menu to add guides, guide toggle chips, and an explicit
///   canvas-edit toggle (switches Pencil input between editing the guide vs drawing).
/// - Bottom row: directly displays the selected guide's parameters without needing a slide-out.
struct DrawingGuideBar: View {
    @ObservedObject var session: EditorSession

    private var addItems: [SlideActionItem] {
        [
            SlideActionItem(id: DrawingGuideKind.perspectiveGrid.rawValue,
                            name: L10n.text("guide.kind.perspectiveGrid"),
                            icon: DrawingGuideKind.perspectiveGrid.icon),
            SlideActionItem(id: DrawingGuideKind.perspectiveEdges.rawValue,
                            name: L10n.text("guide.kind.perspectiveEdges"),
                            icon: DrawingGuideKind.perspectiveEdges.icon),
            SlideActionItem(id: DrawingGuideKind.line.rawValue,
                            name: L10n.text("guide.kind.line"),
                            icon: DrawingGuideKind.line.icon),
            SlideActionItem(id: DrawingGuideKind.ellipse.rawValue,
                            name: L10n.text("guide.kind.ellipse"),
                            icon: DrawingGuideKind.ellipse.icon),
            SlideActionItem(id: DrawingGuideKind.symmetry.rawValue,
                            name: L10n.text("guide.kind.symmetry"),
                            icon: DrawingGuideKind.symmetry.icon),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                SlideActionButton(
                    icon: "plus",
                    label: L10n.text("guide.add"),
                    size: .toolbar,
                    directionPolicy: .fixed(.bottom),
                    onTap: { session.addGuide(.perspectiveGrid) },
                    slide: .menu(items: addItems, currentID: "add", remembersSelection: false) { raw in
                        if let kind = DrawingGuideKind(rawValue: raw) {
                            session.addGuide(kind)
                        }
                    }
                )
                .compactIconTarget()
                .help(L10n.text("guide.add"))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(session.page.guides) { guide in
                            let isSelected = session.selectedGuide?.id == guide.id
                            let tint: Color = guide.kind == .perspectiveEdges ? DrawingGuideOverlay.guideColor(for: guide.colorIndex) : .cyan
                            Button {
                                session.toggleGuide(guide.id)
                            } label: {
                                ControlSymbol(name: guide.kind.icon)
                                    .compactIconTarget()
                                    .foregroundStyle(guide.isEnabled ? tint : Color.secondary)
                                    .background(guide.isEnabled ? tint.opacity(0.22) : Color.clear)
                                    .overlay(Rectangle().stroke(isSelected ? Color.white.opacity(0.35) : Color.clear, lineWidth: 1))
                            }
                            .buttonStyle(ImmediateButtonStyle())
                            .help(guideTitle(guide.kind))
                        }
                    }
                }

                Button {
                    session.isEditingGuideOnCanvas.toggle()
                } label: {
                    ControlSymbol(name: "arrow.up.and.down.and.arrow.left.and.right")
                        .compactIconTarget()
                        .foregroundStyle(session.isEditingGuideOnCanvas ? Color.orange : Color.primary)
                        .background(session.isEditingGuideOnCanvas ? Color.orange.opacity(0.24) : Color.clear)
                }
                .buttonStyle(ImmediateButtonStyle())
                .disabled(session.selectedGuide == nil)
                .help(L10n.text("guide.edit"))
                .accessibilityLabel(L10n.text("guide.edit"))
                .accessibilityAddTraits(session.isEditingGuideOnCanvas ? .isSelected : [])
            }
            .padding(.horizontal, 3)
            .frame(height: 28)

            if var selected = session.selectedGuide {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        if selected.kind == .perspectiveGrid {
                            HStack(spacing: 1) {
                                let axisSpecs: [(Int, String, Color)] = [(0, "X", .red), (1, "Y", .green), (2, "Z", .blue)]
                                ForEach(axisSpecs, id: \.0) { idx, title, color in
                                    let on = idx < selected.enabledAxes.count ? selected.enabledAxes[idx] : true
                                    Button {
                                        var axes = selected.enabledAxes.count >= 3 ? selected.enabledAxes : [true, true, true]
                                        axes[idx].toggle()
                                        selected.enabledAxes = axes
                                        session.updateGuide(selected)
                                    } label: {
                                        Text(verbatim: title)
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .frame(width: 18, height: 18)
                                            .foregroundStyle(on ? color : Color.secondary.opacity(0.45))
                                            .background(on ? color.opacity(0.18) : Color.clear)
                                    }
                                    .buttonStyle(ImmediateButtonStyle())
                                }
                            }
                            Button {
                                selected.angle = 0
                                session.updateGuide(selected)
                            } label: {
                                ControlSymbol(name: "rotate.left").compactIconTarget(.panel)
                            }
                            .buttonStyle(ImmediateButtonStyle())
                            .disabled(abs(selected.angle) < 1e-4)
                            .help(L10n.text("guide.resetRoll"))
                            .accessibilityLabel(L10n.text("guide.resetRoll"))
                        } else if selected.kind == .perspectiveEdges {
                            HStack(spacing: 2) {
                                ForEach(0..<3, id: \.self) { idx in
                                    let c = DrawingGuideOverlay.guideColor(for: idx)
                                    Button {
                                        selected.colorIndex = idx
                                        session.updateGuide(selected)
                                    } label: {
                                        Circle()
                                            .fill(c)
                                            .frame(width: 10, height: 10)
                                            .overlay(Circle().stroke(selected.colorIndex == idx ? Color.white : Color.clear, lineWidth: 1.5))
                                            .frame(width: 16, height: 18)
                                    }
                                    .buttonStyle(ImmediateButtonStyle())
                                }
                            }
                            Button {
                                var segs = selected.resolvedEdgeSegments
                                let last = segs.last ?? GuideSegment(a: selected.origin, b: CGPoint(x: selected.origin.x + 200, y: selected.origin.y))
                                segs.append(GuideSegment(a: CGPoint(x: last.a.x, y: last.a.y + 80), b: CGPoint(x: last.b.x, y: last.b.y + 80)))
                                selected.guideSegments = segs
                                selected.edgePairs = []
                                session.updateGuide(selected)
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 10, weight: .semibold))
                                    .compactIconTarget(.panel)
                            }
                            .buttonStyle(ImmediateButtonStyle())
                            Button {
                                var segs = selected.resolvedEdgeSegments
                                guard segs.count > 2 else { return }
                                segs.removeLast()
                                selected.guideSegments = segs
                                selected.edgePairs = []
                                session.updateGuide(selected)
                            } label: {
                                Image(systemName: "minus")
                                    .font(.system(size: 10, weight: .semibold))
                                    .compactIconTarget(.panel)
                            }
                            .buttonStyle(ImmediateButtonStyle())
                            .disabled(selected.resolvedEdgeSegments.count <= 2)
                        } else if selected.kind == .symmetry {
                            Button {
                                selected.angle = abs(selected.angle - .pi / 2) < 0.01 ? 0 : .pi / 2
                                session.updateGuide(selected)
                            } label: {
                                ControlSymbol(name: "rotate.left").compactIconTarget(.panel)
                            }
                            .buttonStyle(ImmediateButtonStyle())
                            .help(L10n.text("guide.symmetry.toggleAxis"))
                        }
                        Spacer(minLength: 0)
                        Button(role: .destructive) {
                            session.deleteGuide(selected.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 10, weight: .semibold))
                                .compactIconTarget(.panel)
                        }
                        .buttonStyle(ImmediateButtonStyle())
                        .accessibilityLabel(L10n.text("guide.delete"))
                    }
                    HStack(spacing: 6) {
                        if selected.kind == .perspectiveGrid {
                            Text(L10n.text("guide.focalLength")).font(.system(size: 10)).foregroundStyle(.secondary)
                            VerticalDragProperty(
                                text: "\(Int(selected.focalLengthMM.rounded()))mm",
                                label: L10n.text("guide.focalLength"),
                                value: .number(selected.focalLengthMM, 14...135, pointsPerUnit: 2),
                                begin: {},
                                change: { val in
                                    selected.focalLengthMM = val
                                    session.updateGuide(selected)
                                },
                                end: { _ in },
                                emphasized: true,
                                fontSize: 10
                            )
                            .frame(width: 42, height: 18)
                        }
                        Text(L10n.text("guide.dimCanvas")).font(.system(size: 10)).foregroundStyle(.secondary)
                        VerticalDragProperty(
                            text: "\(Int((selected.canvasDimOpacity * 100).rounded()))%",
                            label: L10n.text("guide.dimCanvas"),
                            value: .number(selected.canvasDimOpacity, 0...0.85, pointsPerUnit: 150),
                            begin: {},
                            change: { val in
                                selected.canvasDimOpacity = val
                                session.updateGuide(selected)
                            },
                            end: { _ in },
                            emphasized: true,
                            fontSize: 10
                        )
                        .frame(width: 36, height: 18)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .background(Color(red: 0.18, green: 0.19, blue: 0.20))
            }
            Spacer(minLength: 0)
        }
        .background(Color(red: 0.15, green: 0.16, blue: 0.17))
    }

    private func guideTitle(_ kind: DrawingGuideKind) -> String {
        switch kind {
        case .perspectiveGrid: L10n.text("guide.kind.perspectiveGrid")
        case .perspectiveEdges: L10n.text("guide.kind.perspectiveEdges")
        case .line: L10n.text("guide.kind.line")
        case .ellipse: L10n.text("guide.kind.ellipse")
        case .symmetry: L10n.text("guide.kind.symmetry")
        }
    }
}
