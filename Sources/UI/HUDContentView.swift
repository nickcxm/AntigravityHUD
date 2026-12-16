import AppKit
import Combine
import SwiftUI

/// HUD 状态管理视图模型
@MainActor
final class HUDViewModel: ObservableObject {
    @Published var analysis: PaceAnalysis?
    @Published var fetchErrorMessage: String?
    @Published var isRefreshing: Bool = false
    @Published var isAccessibilityTrusted: Bool = false
    @Published var alwaysShowHUD: Bool = false
    @Published var launchAtLogin: Bool = false
    @Published var launchAtLoginRequiresApproval: Bool = false
    @Published var launchAtLoginMessage: String?
    @Published var offsetX: Double = UserDefaults.standard.double(forKey: "AntigravityHUD.anchorOffsetX")
    @Published var offsetY: Double = UserDefaults.standard.double(forKey: "AntigravityHUD.anchorOffsetY")
    @Published var offsetSavedHint: Bool = false

    private let fetcher: QuotaFetcher
    private let analyzer: PaceAnalyzer
    var onLayoutChanged: (() -> Void)?
    var onOpenMainWindow: (() -> Void)?
    var onRequestAccessibilityPermission: (() -> Void)?
    var onRecheckPermission: (() -> Void)?
    var onAlwaysShowChanged: ((Bool) -> Void)?
    var onOffsetPreviewChanged: ((Double, Double) -> Void)?
    var onOffsetSaved: ((Double, Double) -> Void)?

    init(fetcher: QuotaFetcher, analyzer: PaceAnalyzer) {
        self.fetcher = fetcher
        self.analyzer = analyzer
        refreshLaunchAtLoginStatus()
    }

    func refresh(manual: Bool = false) {
        guard !isRefreshing else { return }
        isRefreshing = true

        Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await self.fetcher.fetchQuota()
                let result = self.analyzer.analyze(snapshot: snapshot)
                self.analysis = result
                self.fetchErrorMessage = nil
            } catch {
                self.analysis = nil
                self.fetchErrorMessage = error.localizedDescription
            }
            self.isRefreshing = false
            self.onLayoutChanged?()
        }
    }

    func resetBaselineRate() {
        analyzer.resetBaseline()
        if let snapshot = analysis?.snapshot {
            analysis = analyzer.analyze(snapshot: snapshot)
        }
    }

    func nudgeOffset(dx: Double, dy: Double) {
        offsetX += dx
        offsetY += dy
        offsetSavedHint = false
        onOffsetPreviewChanged?(offsetX, offsetY)
    }

    func saveOffset() {
        onOffsetSaved?(offsetX, offsetY)
        offsetSavedHint = true
    }

    func resetOffset() {
        offsetX = 0
        offsetY = 0
        onOffsetSaved?(0, 0)
        offsetSavedHint = true
    }

    func refreshLaunchAtLoginStatus() {
        let status = LaunchAtLoginManager.status
        launchAtLogin = (status == .enabled)
        launchAtLoginRequiresApproval = (status == .requiresApproval)
        if status == .requiresApproval {
            launchAtLoginMessage = "请在「系统设置 → 通用 → 登录项」中允许 AntigravityHUD 在后台运行。"
        } else {
            launchAtLoginMessage = nil
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLoginManager.setEnabled(enabled)
            refreshLaunchAtLoginStatus()
        } catch {
            refreshLaunchAtLoginStatus()
            launchAtLoginMessage = "设置开机自启动失败：\(error.localizedDescription)"
        }
    }

    func openLoginItemsSettings() {
        LaunchAtLoginManager.openLoginItemsSettings()
    }
}

/// AppKit 毛玻璃材质包装
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

/// 精简毛玻璃 HUD：上面周额度进度条+百分比，下面 5h 额度进度条+百分比，右侧配速评估
struct HUDContentView: View {
    @ObservedObject var viewModel: HUDViewModel

    var body: some View {
        HStack(spacing: 8) {
            if let analysis = viewModel.analysis {
                VStack(alignment: .leading, spacing: 1.5) {
                    compactBarRow(
                        label: "周",
                        percent: analysis.snapshot.weeklyRemainingPercent,
                        resetSeconds: max(0, analysis.snapshot.weeklyResetDate.timeIntervalSinceNow),
                        tint: analysis.status.accentColor
                    )
                    compactBarRow(
                        label: "5h",
                        percent: analysis.snapshot.fiveHourRemainingPercent,
                        resetSeconds: max(0, analysis.snapshot.fiveHourResetDate.timeIntervalSinceNow),
                        tint: analysis.snapshot.fiveHourRemainingPercent < 20 ? .red : .accentColor
                    )
                }

                Divider()
                    .frame(height: 16)
                    .opacity(0.35)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(analysis.status.accentColor)
                            .frame(width: 6, height: 6)
                        Text(analysis.status.shortLabel)
                            .font(.system(size: 10, weight: .semibold))
                    }
                    Text(String(format: "可用 %.1f 天", analysis.estimatedDaysUntilDepletion))
                        .font(.system(size: 8.5, weight: .medium, design: .rounded))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            } else if viewModel.fetchErrorMessage != nil {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 6, height: 6)
                    Text("获取不到")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.orange)
                }
            } else {
                Text("加载中...")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .fixedSize()
        .background(
            VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
        )
        .clipShape(Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
        )
        .onTapGesture {
            viewModel.onOpenMainWindow?()
        }
    }

    private func compactBarRow(
        label: String,
        percent: Double,
        resetSeconds: TimeInterval,
        tint: Color
    ) -> some View {
        let clamped = min(100, max(0, percent))
        return HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(width: 13, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.14))
                    Capsule()
                        .fill(tint)
                        .frame(width: geo.size.width * (clamped / 100.0))
                }
            }
            .frame(width: 48, height: 3)

            Text("\(Int(clamped.rounded()))%")
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 34, alignment: .trailing)

            Text(formatCompactReset(resetSeconds))
                .font(.system(size: 8.5, weight: .medium, design: .rounded))
                .foregroundColor(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 34, alignment: .trailing)
        }
    }

    private func formatCompactReset(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 {
            return "\(days)d\(hours)h"
        }
        if hours > 0 {
            return "\(hours)h\(minutes)m"
        }
        return "\(minutes)m"
    }
}
