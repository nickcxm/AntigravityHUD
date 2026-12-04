import AppKit
import ApplicationServices
import Foundation

/// 窗口追踪状态回调数据结构（Cocoa 坐标系：左下角为原点）
struct TrackedWindowState: Equatable {
    let isVisible: Bool
    /// 悬浮胶囊顶部中点或右上角锚点（Cocoa 坐标）
    let anchorTopCenter: CGPoint
    let targetPID: pid_t?
}

/// 基于 Accessibility API 的 Antigravity 窗口追踪与磁吸定位器
final class WindowTracker {
    private enum Keys {
        static let offsetX = "AntigravityHUD.anchorOffsetX"
        static let offsetY = "AntigravityHUD.anchorOffsetY"
    }

    var onWindowStateChanged: ((TrackedWindowState) -> Void)?
    var onPermissionChanged: ((Bool) -> Void)?

    private(set) var anchorOffset: CGPoint
    private var permissionTimer: Timer?
    private var fallbackPollTimer: Timer?
    private var axObserver: AXObserver?
    private var observedPID: pid_t?
    private var observedWindow: AXUIElement?

    init() {
        let x = UserDefaults.standard.double(forKey: Keys.offsetX)
        let y = UserDefaults.standard.double(forKey: Keys.offsetY)
        self.anchorOffset = CGPoint(x: x, y: y)
    }

    func setAnchorOffset(x: Double, y: Double) {
        anchorOffset = CGPoint(x: x, y: y)
        refreshTargetWindow()
    }

    func saveAnchorOffset(x: Double, y: Double) {
        anchorOffset = CGPoint(x: x, y: y)
        UserDefaults.standard.set(x, forKey: Keys.offsetX)
        UserDefaults.standard.set(y, forKey: Keys.offsetY)
        refreshTargetWindow()
    }

    private let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "com.mitchellh.ghostty"
    ]

    deinit {
        stop()
    }

    /// 启动窗口追踪（包含辅助功能权限检查）
    func start() {
        checkAccessibilityPermissionAndStart()
    }

    func stop() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        fallbackPollTimer?.invalidate()
        fallbackPollTimer = nil
        detachObserver()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    // MARK: - 辅助功能权限检查与引导

    var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    private func checkAccessibilityPermissionAndStart() {
        let trusted = AXIsProcessTrusted()
        onPermissionChanged?(trusted)

        if trusted {
            beginTracking()
            return
        }

        // 不在启动时自动弹窗打扰用户，由主窗口展示状态并提供手动引导；后台静默轮询直到权限生效
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            if AXIsProcessTrusted() {
                timer.invalidate()
                self.permissionTimer = nil
                self.onPermissionChanged?(true)
                self.beginTracking()
            }
        }
    }

    /// 用户在主窗口主动点击授权时调用
    func openAccessibilitySettings() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func recheckPermission() -> Bool {
        let trusted = AXIsProcessTrusted()
        onPermissionChanged?(trusted)
        if trusted {
            permissionTimer?.invalidate()
            permissionTimer = nil
            if fallbackPollTimer == nil {
                beginTracking()
            } else {
                refreshTargetWindow()
            }
        }
        return trusted
    }

    // MARK: - 监听目标应用与窗口变化

    private func beginTracking() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self,
            selector: #selector(workspaceDidChange(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(workspaceDidChange(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(workspaceDidChange(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(workspaceDidChange(_:)),
            name: NSWorkspace.didHideApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(workspaceDidChange(_:)),
            name: NSWorkspace.didUnhideApplicationNotification,
            object: nil
        )

        // 低频兜底轮询，防止部分 Electron/终端窗口未触发 AX 通知时位置漂移
        fallbackPollTimer?.invalidate()
        fallbackPollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refreshTargetWindow()
        }

        refreshTargetWindow()
    }

    @objc private func workspaceDidChange(_ notification: Notification) {
        refreshTargetWindow()
    }

    func refreshTargetWindow() {
        guard AXIsProcessTrusted() else { return }

        guard let targetApp = findTargetApplication() else {
            detachObserver()
            emitState(TrackedWindowState(isVisible: false, anchorTopCenter: .zero, targetPID: nil))
            return
        }

        if targetApp.isHidden {
            emitState(TrackedWindowState(isVisible: false, anchorTopCenter: .zero, targetPID: targetApp.processIdentifier))
            return
        }

        if observedPID != targetApp.processIdentifier {
            attachObserver(to: targetApp.processIdentifier)
        }

        let appElement = AXUIElementCreateApplication(targetApp.processIdentifier)
        guard let windowElement = resolveTargetWindow(for: appElement) else {
            emitState(TrackedWindowState(isVisible: false, anchorTopCenter: .zero, targetPID: targetApp.processIdentifier))
            return
        }

        if isWindowMinimized(windowElement) {
            emitState(TrackedWindowState(isVisible: false, anchorTopCenter: .zero, targetPID: targetApp.processIdentifier))
            return
        }

        guard let axFrame = readWindowFrame(windowElement) else {
            emitState(TrackedWindowState(isVisible: false, anchorTopCenter: .zero, targetPID: targetApp.processIdentifier))
            return
        }

        // 若目标应用未激活且被其他全屏/前置窗口遮挡，自动隐藏悬浮窗
        if !targetApp.isActive && isOccludedByFrontmostWindow(targetPID: targetApp.processIdentifier, targetAXFrame: axFrame) {
            emitState(TrackedWindowState(isVisible: false, anchorTopCenter: .zero, targetPID: targetApp.processIdentifier))
            return
        }

        let anchor = calculateCocoaAnchor(fromAXFrame: axFrame)
        emitState(TrackedWindowState(isVisible: true, anchorTopCenter: anchor, targetPID: targetApp.processIdentifier))
    }

    // MARK: - 目标进程匹配

    private func findTargetApplication() -> NSRunningApplication? {
        let runningApps = NSWorkspace.shared.runningApplications

        // 1. 优先匹配前置应用（Antigravity 本身或标题含 agy/antigravity 的终端）
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           matchesTargetApp(frontmost) {
            return frontmost
        }

        // 2. 其次在后台运行应用中查找 Antigravity 主窗口（排除自身）
        let selfPID = ProcessInfo.processInfo.processIdentifier
        return runningApps.first { app in
            guard app.processIdentifier != selfPID, !app.isTerminated else { return false }
            let name = app.localizedName?.lowercased() ?? ""
            let bundleID = app.bundleIdentifier?.lowercased() ?? ""
            return (name.contains("antigravity") || bundleID.contains("antigravity")) && !name.contains("hud")
        }
    }

    private func matchesTargetApp(_ app: NSRunningApplication) -> Bool {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        guard app.processIdentifier != selfPID, !app.isTerminated else { return false }

        let name = app.localizedName?.lowercased() ?? ""
        let bundleID = app.bundleIdentifier?.lowercased() ?? ""
        if (name.contains("antigravity") || bundleID.contains("antigravity")) && !name.contains("hud") {
            return true
        }

        // 兼容终端窗口标题包含 agy / antigravity 的场景
        if let rawBundle = app.bundleIdentifier, terminalBundleIDs.contains(rawBundle) {
            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            if let winEl = resolveTargetWindow(for: appEl),
               let title = readStringAttribute(winEl, attribute: kAXTitleAttribute as CFString)?.lowercased() {
                return title.contains("agy") || title.contains("antigravity")
            }
        }

        return false
    }

    // MARK: - AXObserver 管理

    private func attachObserver(to pid: pid_t) {
        detachObserver()

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
            DispatchQueue.main.async {
                tracker.refreshTargetWindow()
            }
        }

        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else {
            return
        }

        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let notifications: [String] = [
            kAXMovedNotification,
            kAXResizedNotification,
            kAXFocusedWindowChangedNotification,
            kAXWindowMiniaturizedNotification,
            kAXWindowDeminiaturizedNotification,
            kAXApplicationHiddenNotification,
            kAXApplicationShownNotification
        ]

        for notification in notifications {
            AXObserverAddNotification(observer, appElement, notification as CFString, refcon)
        }

        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .defaultMode
        )

        self.axObserver = observer
        self.observedPID = pid
    }

    private func detachObserver() {
        if let observer = axObserver {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                .defaultMode
            )
        }
        axObserver = nil
        observedPID = nil
        observedWindow = nil
    }

    // MARK: - AX 属性读取与坐标转换

    private func resolveTargetWindow(for appElement: AXUIElement) -> AXUIElement? {
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
           let focused = focusedRef {
            return (focused as! AXUIElement)
        }

        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let windows = windowsRef as? [AXUIElement],
           let first = windows.first {
            return first
        }

        return nil
    }

    private func readWindowFrame(_ window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?

        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef else {
            return nil
        }

        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else {
            return nil
        }

        return CGRect(origin: point, size: size)
    }

    private func isWindowMinimized(_ window: AXUIElement) -> Bool {
        var minRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minRef) == .success,
              let num = minRef as? NSNumber else {
            return false
        }
        return num.boolValue
    }

    private func readStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &valueRef) == .success else {
            return nil
        }
        return valueRef as? String
    }

    /// 将 AX 左上角原点坐标转换为 Cocoa 左下角原点坐标，并锚定在目标窗口顶部标题栏右侧偏左（支持自定义偏移）
    private func calculateCocoaAnchor(fromAXFrame axFrame: CGRect) -> CGPoint {
        let primaryScreenHeight = NSScreen.screens.first?.frame.height ?? 0
        // AX Y 轴向下，Cocoa Y 轴向上：窗口顶边在 Cocoa 中的 Y = primaryScreenHeight - axFrame.origin.y
        let cocoaWindowTop = primaryScreenHeight - axFrame.origin.y
        // 锚定在距右上角 140pt + 用户微调 X 偏移
        let anchorX = max(axFrame.minX + 60, axFrame.maxX - 140 + anchorOffset.x)
        // 标题栏高度约 28pt，胶囊顶部略低于窗口顶边 2pt + 用户微调 Y 偏移（正数向上，负数向下）
        let anchorTopY = cocoaWindowTop - 2 + anchorOffset.y
        return CGPoint(x: anchorX, y: anchorTopY)
    }

    /// 判断目标窗口是否被前置应用（如全屏窗口或其他窗口）遮挡
    private func isOccludedByFrontmostWindow(targetPID: pid_t, targetAXFrame: CGRect) -> Bool {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return false }
        let frontPID = frontmost.processIdentifier
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if frontPID == targetPID || frontPID == selfPID {
            return false
        }

        // 检查屏幕上在目标窗口之上的窗口是否覆盖了锚点区域
        let anchorAXPoint = CGPoint(
            x: max(targetAXFrame.minX + 90, targetAXFrame.maxX - 140),
            y: targetAXFrame.minY + 14
        )

        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }

        for info in infoList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t else { continue }
            if ownerPID == targetPID {
                // 已经扫描到目标窗口本身，说明上方没有遮挡窗口
                return false
            }
            if ownerPID == selfPID { continue }

            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            if layer != 0 { continue }

            if let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
               let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
               bounds.contains(anchorAXPoint) {
                return true
            }
        }
        return false
    }

    private func emitState(_ state: TrackedWindowState) {
        DispatchQueue.main.async { [weak self] in
            self?.onWindowStateChanged?(state)
        }
    }
}
