import AppKit
import SwiftUI

/// 在非激活悬浮面板上持续追踪鼠标移入/移出的 NSHostingView
private final class HoverTrackingHostingView<Content: View>: NSHostingView<Content> {
    var onHoverChanged: ((Bool) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(false)
    }
}

/// 无焦点抢占的悬浮 NSPanel 容器
final class FloatingHUDPanel: NSPanel {
    private let hostingView: HoverTrackingHostingView<HUDContentView>
    private weak var viewModel: HUDViewModel?
    private var lastAnchorTopCenter: CGPoint = .zero
    private var isWindowVisible: Bool = false

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(viewModel: HUDViewModel) {
        self.viewModel = viewModel
        let rootView = HUDContentView(viewModel: viewModel)
        self.hostingView = HoverTrackingHostingView(rootView: rootView)

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 150, height: 26),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        hostingView.onHoverChanged = { [weak viewModel] hovering in
            Task { @MainActor in
                viewModel?.isHoveringHUD = hovering
            }
        }
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        contentView = hostingView
    }

    /// 更新锚点与显隐状态
    func updatePosition(state: TrackedWindowState, forceVisible: Bool = false) {
        let shouldShow = state.isVisible || forceVisible
        if shouldShow {
            if state.isVisible {
                lastAnchorTopCenter = state.anchorTopCenter
            } else if lastAnchorTopCenter == .zero, let screen = NSScreen.main {
                lastAnchorTopCenter = CGPoint(
                    x: screen.visibleFrame.maxX - 180,
                    y: screen.visibleFrame.maxY - 12
                )
            }
            isWindowVisible = true
            layoutPanel(at: lastAnchorTopCenter)
            if !isVisible {
                orderFrontRegardless()
            }
        } else {
            isWindowVisible = false
            if isVisible {
                orderOut(nil)
            }
            Task { @MainActor [weak viewModel] in
                viewModel?.isHoveringHUD = false
                viewModel?.isHoveringCloseButton = false
            }
        }
    }

    /// 当内容尺寸变化（收起/展开）时，保持顶部锚点不变并向下平滑调整高度
    func refreshLayoutForContentSize() {
        guard isWindowVisible else { return }
        layoutPanel(at: lastAnchorTopCenter)
    }

    private func layoutPanel(at anchorTopCenter: CGPoint) {
        let fittingSize = hostingView.fittingSize
        let width = max(110, fittingSize.width)
        let height = max(22, fittingSize.height)
        let overflow = HUDContentView.closeButtonOverflow

        var originX = anchorTopCenter.x - (width - overflow) / 2.0
        var originY = anchorTopCenter.y - (height - overflow)

        // 防止悬浮窗超出主屏幕或当前屏幕可见区域
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(anchorTopCenter) }) ?? NSScreen.main {
            let visible = screen.visibleFrame
            originX = min(max(originX, visible.minX + 8), visible.maxX - width - 8)
            originY = max(originY, visible.minY + 8)
        }

        let targetFrame = NSRect(x: originX, y: originY, width: width, height: height)
        setFrame(targetFrame, display: true, animate: false)
    }
}
