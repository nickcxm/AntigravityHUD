import AppKit
import SwiftUI

/// 无焦点抢占的悬浮 NSPanel 容器
final class FloatingHUDPanel: NSPanel {
    private let hostingView: NSHostingView<HUDContentView>
    private var lastAnchorTopCenter: CGPoint = .zero
    private var isWindowVisible: Bool = false

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(viewModel: HUDViewModel) {
        let rootView = HUDContentView(viewModel: viewModel)
        self.hostingView = NSHostingView(rootView: rootView)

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
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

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

        var originX = anchorTopCenter.x - width / 2.0
        var originY = anchorTopCenter.y - height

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
