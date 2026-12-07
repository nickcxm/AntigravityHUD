import AppKit
import Foundation
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panel: FloatingHUDPanel?
    private var mainWindow: NSWindow?
    private var windowTracker: WindowTracker?
    private var refreshTimer: Timer?
    private var lastWindowState = TrackedWindowState(isVisible: false, anchorTopCenter: .zero, targetPID: nil)
    private var alwaysShowHUDForDebug = false

    private let quotaFetcher = QuotaFetcher()
    private let paceAnalyzer = PaceAnalyzer()
    private var viewModel: HUDViewModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let vm = HUDViewModel(fetcher: quotaFetcher, analyzer: paceAnalyzer)
        self.viewModel = vm

        let hudPanel = FloatingHUDPanel(viewModel: vm)
        self.panel = hudPanel

        vm.onLayoutChanged = { [weak hudPanel] in
            hudPanel?.refreshLayoutForContentSize()
        }
        vm.onOpenMainWindow = { [weak self] in
            self?.openMainWindow()
        }
        vm.onRequestAccessibilityPermission = { [weak self] in
            self?.windowTracker?.openAccessibilitySettings()
        }
        vm.onRecheckPermission = { [weak self] in
            guard let self else { return }
            let trusted = self.windowTracker?.recheckPermission() ?? false
            Task { @MainActor in
                self.viewModel?.isAccessibilityTrusted = trusted
            }
        }
        vm.onAlwaysShowChanged = { [weak self] enabled in
            guard let self else { return }
            self.alwaysShowHUDForDebug = enabled
            self.panel?.updatePosition(state: self.lastWindowState, forceVisible: enabled)
        }
        vm.onOffsetPreviewChanged = { [weak self] x, y in
            self?.windowTracker?.setAnchorOffset(x: x, y: y)
        }
        vm.onOffsetSaved = { [weak self] x, y in
            self?.windowTracker?.saveAnchorOffset(x: x, y: y)
        }

        setupWindowTracker()

        vm.refresh(manual: true)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak vm] _ in
            Task { @MainActor in
                vm?.refresh(manual: false)
            }
        }

        // 开机刚登录自动启动且已授权辅助功能时静默驻留后台，否则打开主窗口
        let isLikelyLoginLaunch = LaunchAtLoginManager.isEnabled
            && (windowTracker?.recheckPermission() ?? false)
            && ProcessInfo.processInfo.systemUptime < 180
        if !isLikelyLoginLaunch {
            openMainWindow()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        windowTracker?.stop()
    }

    // MARK: - 主窗口

    @objc func openMainWindow() {
        guard let vm = viewModel else { return }

        if mainWindow == nil {
            let dashboard = MainDashboardView(viewModel: vm)
            let hosting = NSHostingController(rootView: dashboard)
            let window = NSWindow(contentViewController: hosting)
            window.title = "Antigravity Quota HUD"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 480, height: 580))
            window.center()
            window.isReleasedWhenClosed = false
            self.mainWindow = window
        }

        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Window Tracker

    private func setupWindowTracker() {
        let tracker = WindowTracker()
        tracker.onPermissionChanged = { [weak self] trusted in
            Task { @MainActor in
                self?.viewModel?.isAccessibilityTrusted = trusted
            }
        }
        tracker.onWindowStateChanged = { [weak self] state in
            guard let self else { return }
            self.lastWindowState = state
            self.panel?.updatePosition(state: state, forceVisible: self.alwaysShowHUDForDebug)
        }
        self.windowTracker = tracker
        tracker.start()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
