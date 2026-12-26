import SwiftUI
import UIKit

struct SlideActionItem: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: String
}

enum SlideAction {
    /// Drag in the resolved direction to open a popup menu; release on an item to execute it.
    /// When `remembersSelection` is false, tapping always runs `onTap` without switching the displayed icon.
    case menu(items: [SlideActionItem], currentID: String, remembersSelection: Bool = true, onSelect: (String) -> Void)
    /// Drag past the button edge in the resolved direction and release to trigger an auxiliary action (e.g. expand inline panel).
    case trigger(isExpanded: Bool, onTrigger: () -> Void)
}

/// Unified tap + directional slide button.
/// Replaces `SlideSelectToolControl` and `SlideOutButton`.
struct SlideActionButton: UIViewRepresentable {
    @AppStorage(AppLanguage.preferenceKey) private var interfaceLanguage = AppLanguage.system.rawValue
    @Environment(\.dockEdge) private var dockEdge

    let icon: String
    let label: String
    var isSelected = false
    var size: CompactButtonSize = .toolbar
    var directionPolicy: SlideDirectionPolicy = .fixed(.bottom)
    let onTap: () -> Void
    let slide: SlideAction

    func makeUIView(context: Context) -> SlideActionButtonView { SlideActionButtonView() }

    func updateUIView(_ view: SlideActionButtonView, context: Context) {
        let _ = interfaceLanguage
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        view.configure(icon: icon, label: label, isSelected: isSelected,
                       size: size, direction: directionPolicy.resolve(for: dockEdge),
                       enabled: context.environment.isEnabled, onTap: onTap, slide: slide)
    }

    static func dismantleUIView(_ view: SlideActionButtonView, coordinator: ()) {
        view.cleanup()
    }
}

final class SlideActionButtonView: UIControl, UIGestureRecognizerDelegate {
    private let iconView = UIImageView()
    private let indicator = UIView()
    private var artwork = ControlSymbolArtwork.metrics(for: "pencil.tip")
    private var buttonSize: CompactButtonSize = .toolbar
    private var direction: SlideDirection = .bottom
    private var onTap: (() -> Void)?
    private var slide: SlideAction = .trigger(isExpanded: false, onTrigger: {})

    // Menu state
    private var panel: UIScrollView?
    private var rows: [UIButton] = []
    private var hoveredID: String?
    private var sliding = false
    private weak var popupWindow: UIWindow?
    private var outsideTap: UITapGestureRecognizer?

    // Trigger-on-release state
    private var pendingTrigger = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        iconView.contentMode = .center
        iconView.clipsToBounds = false
        iconView.tintColor = .white
        iconView.isUserInteractionEnabled = false
        indicator.isUserInteractionEnabled = false
        addSubview(iconView)
        addSubview(indicator)
        isAccessibilityElement = true
        NotificationCenter.default.addObserver(self, selector: #selector(closeMenu),
            name: UIApplication.willResignActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(icon: String, label: String, isSelected: Bool,
                   size: CompactButtonSize, direction: SlideDirection,
                   enabled: Bool, onTap: @escaping () -> Void, slide: SlideAction) {
        if !enabled { closeMenu(); pendingTrigger = false }
        if case .menu(let newItems, _, _, _) = slide,
           case .menu(let oldItems, _, _, _) = self.slide,
           panel != nil, newItems != oldItems {
            closeMenu()
        }
        self.buttonSize = size
        self.direction = direction
        self.onTap = onTap
        self.slide = slide
        self.isSelected = isSelected
        self.isEnabled = enabled

        let resolvedSymbol: String
        if case .menu(let items, let currentID, _, _) = slide,
           let current = items.first(where: { $0.id == currentID }) {
            resolvedSymbol = current.icon
            accessibilityLabel = current.name
            accessibilityHint = L10n.text("点按使用当前工具；向右滑动展开，移动到工具上松开选择")
            accessibilityCustomActions = [UIAccessibilityCustomAction(name: L10n.text("展开工具"), target: self, selector: #selector(accessibilityOpen))]
        } else {
            resolvedSymbol = icon
            accessibilityLabel = label
            accessibilityHint = L10n.text("单击开关；按住向下移出按钮并松开展开参数")
            accessibilityCustomActions = [UIAccessibilityCustomAction(name: L10n.text("展开参数"), target: self, selector: #selector(accessibilityOpen))]
        }

        if size == .tool {
            artwork = ControlSymbolArtwork(pointSize: 17, offset: .zero)
            iconView.image = UIImage(systemName: resolvedSymbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 17)) ?? UIImage(systemName: "pencil.tip")
        } else {
            artwork = ControlSymbolArtwork.metrics(for: resolvedSymbol)
            iconView.image = UIImage(systemName: resolvedSymbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: artwork.pointSize, weight: .regular))
                ?? UIImage(systemName: "pencil.tip")
        }

        accessibilityTraits = isSelected ? [.button, .selected] : [.button]
        setNeedsLayout()
        refreshAppearance()
    }

    func cleanup() {
        cancelTracking(with: nil)
        closeMenu()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let shift = buttonSize == .tool ? .zero : direction.iconOffset
        iconView.frame = bounds.offsetBy(dx: artwork.offset.width + shift.width, dy: artwork.offset.height + shift.height)
        indicator.frame = direction.indicatorFrame(in: bounds)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { closeMenu() }
    }

    // MARK: - Touch tracking

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard isEnabled else { return false }
        sliding = false
        pendingTrigger = false
        isHighlighted = true
        refreshAppearance()
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let loc = touch.location(in: self)
        switch slide {
        case .menu:
            if direction.isTriggered(loc, in: bounds), !sliding {
                sliding = true
                openMenu()
            }
            updateMenuHover(touch)
            isHighlighted = bounds.contains(loc)
        case .trigger:
            pendingTrigger = direction.isTriggered(loc, in: bounds)
            isHighlighted = bounds.contains(loc) || pendingTrigger
        }
        refreshAppearance()
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        switch slide {
        case .menu(_, _, _, let onSelect):
            if let touch { updateMenuHover(touch) }
            let chosen = sliding ? hoveredID : nil
            let tapped = !sliding && touch.map { bounds.contains($0.location(in: self)) } == true
            closeMenu()
            guard isEnabled else { return }
            if let chosen { onSelect(chosen) }
            else if tapped { onTap?() }
        case .trigger(_, let onTrigger):
            let shouldTrigger = pendingTrigger
            let tapped = !shouldTrigger && touch.map { bounds.contains($0.location(in: self)) } == true
            pendingTrigger = false
            isHighlighted = false
            refreshAppearance()
            guard isEnabled else { return }
            if shouldTrigger { onTrigger() }
            else if tapped { onTap?() }
        }
    }

    override func cancelTracking(with event: UIEvent?) {
        super.cancelTracking(with: event)
        pendingTrigger = false
        isHighlighted = false
        closeMenu()
        refreshAppearance()
    }

    // MARK: - Popup menu

    private func openMenu() {
        guard panel == nil, let window,
              case .menu(let items, let currentID, _, _) = slide,
              !items.isEmpty else { return }
        let popup = UIScrollView()
        popup.bounces = false
        popup.showsVerticalScrollIndicator = true
        popup.backgroundColor = UIColor(white: 0.12, alpha: 1)
        popup.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        popup.layer.borderWidth = 1
        let anchor = convert(bounds, to: window)
        let safe = window.bounds.inset(by: window.safeAreaInsets).insetBy(dx: 4, dy: 4)
        let width: CGFloat = min(142, safe.width)
        let contentHeight = CGFloat(items.count) * 30 + 6
        let height = min(contentHeight, safe.height)
        popup.contentSize = CGSize(width: width, height: contentHeight)
        let current = CGFloat(items.firstIndex { $0.id == currentID } ?? 0)
        popup.frame = direction.popupFrame(anchor: anchor, size: CGSize(width: width, height: height),
                                           safe: safe, currentRowOffset: current * 30)
        rows = items.enumerated().map { index, item in
            let row = ImmediateFeedbackButton(type: .custom)
            row.tag = index
            row.frame = CGRect(x: 3, y: 3 + CGFloat(index) * 30, width: width - 6, height: 30)
            let image = UIImageView(image: UIImage(systemName: item.icon,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15)) ?? UIImage(systemName: "pencil.tip"))
            image.tintColor = .white
            image.contentMode = .center
            image.frame = CGRect(x: 6, y: 5, width: 20, height: 20)
            image.isUserInteractionEnabled = false
            row.addSubview(image)
            let label = UILabel(frame: CGRect(x: 34, y: 0, width: width - 43, height: 30))
            label.font = .systemFont(ofSize: 12)
            label.textColor = .white
            label.text = item.name
            label.isUserInteractionEnabled = false
            row.addSubview(label)
            row.accessibilityLabel = item.name
            row.addTarget(self, action: #selector(rowTapped(_:)), for: .touchUpInside)
            popup.addSubview(row)
            return row
        }
        popup.contentOffset.y = min(max(0, current * 30 - height / 2 + 18), contentHeight - height)
        panel = popup
        popupWindow = window
        window.addSubview(popup)
        let outside = UITapGestureRecognizer(target: self, action: #selector(closeMenu))
        outside.cancelsTouchesInView = false
        outside.delegate = self
        window.addGestureRecognizer(outside)
        outsideTap = outside
        refreshAppearance()
    }

    private func updateMenuHover(_ touch: UITouch) {
        guard let panel, case .menu(let items, _, _, _) = slide else { return }
        let point = touch.location(in: panel)
        hoveredID = nil
        for (index, row) in rows.enumerated() where row.frame.contains(point) {
            hoveredID = items[index].id
            break
        }
    }

    @objc private func rowTapped(_ sender: UIButton) {
        guard case .menu(let items, _, _, let onSelect) = slide, items.indices.contains(sender.tag) else { return }
        let id = items[sender.tag].id
        closeMenu()
        onSelect(id)
    }

    @objc private func accessibilityOpen() -> Bool {
        switch slide {
        case .menu: openMenu()
        case .trigger(_, let onTrigger): onTrigger()
        }
        return true
    }

    @objc private func closeMenu() {
        panel?.removeFromSuperview()
        panel = nil
        rows.removeAll()
        hoveredID = nil
        sliding = false
        if let outsideTap, let popupWindow { popupWindow.removeGestureRecognizer(outsideTap) }
        outsideTap = nil
        popupWindow = nil
        isHighlighted = false
        refreshAppearance()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let panel else { return false }
        return !panel.bounds.contains(touch.location(in: panel))
    }

    // MARK: - Appearance

    private func refreshAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        alpha = isEnabled ? 1 : 0.35

        let activeAccent: Bool
        switch slide {
        case .menu(let items, let currentID, let remembersSelection, _):
            activeAccent = panel != nil
            backgroundColor = isHighlighted ? UIColor.white.withAlphaComponent(0.18)
                : isSelected ? UIColor.gray.withAlphaComponent(0.4) : .clear
            for (index, row) in rows.enumerated() where items.indices.contains(index) {
                let id = items[index].id
                row.backgroundColor = id == hoveredID ? UIColor.systemBlue.withAlphaComponent(0.45)
                    : (remembersSelection && id == currentID) ? UIColor.white.withAlphaComponent(0.14) : .clear
            }
        case .trigger(let isExpanded, _):
            activeAccent = isExpanded || pendingTrigger
            backgroundColor = isHighlighted ? UIColor.white.withAlphaComponent(0.18)
                : isSelected ? UIColor.systemBlue.withAlphaComponent(0.25) : .clear
            iconView.tintColor = isSelected ? .systemBlue : .white
        }
        indicator.backgroundColor = SlideDirection.indicatorColor(active: activeAccent)
    }
}
