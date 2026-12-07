import SwiftUI

/// 主程序详情与权限管理窗口视图
struct MainDashboardView: View {
    @ObservedObject var viewModel: HUDViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSection
                permissionsSection
                planAndCreditsSection
                quotaGroupsSection
                paceAnalysisSection
                modelQuotasSection
                controlsSection
            }
            .padding(20)
        }
        .frame(minWidth: 460, minHeight: 540)
        .onAppear {
            viewModel.refreshLaunchAtLoginStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            viewModel.refreshLaunchAtLoginStatus()
        }
    }

    // MARK: - 顶部概览

    private var headerSection: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill((viewModel.analysis?.status.accentColor ?? .gray).opacity(0.18))
                    .frame(width: 42, height: 42)
                Circle()
                    .fill(viewModel.analysis?.status.accentColor ?? .gray)
                    .frame(width: 14, height: 14)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("Antigravity Quota HUD")
                        .font(.system(size: 16, weight: .bold))
                    if let status = viewModel.analysis?.status {
                        Text("\(status.emoji) \(status.shortLabel)")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(status.accentColor.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
                if let snapshot = viewModel.analysis?.snapshot {
                    Text("数据源：实时本地服务 (PID \(snapshot.serverPID ?? 0) · 端口 \(snapshot.serverPort ?? 0))")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                } else if let errorMsg = viewModel.fetchErrorMessage {
                    Text("获取不到：\(errorMsg)")
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                } else {
                    Text("正在读取额度数据...")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            Button {
                viewModel.refresh(manual: true)
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .disabled(viewModel.isRefreshing)
        }
    }

    // MARK: - 权限检测

    private var permissionsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: viewModel.isAccessibilityTrusted ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(viewModel.isAccessibilityTrusted ? .green : .orange)
                    Text("辅助功能权限 (Accessibility)")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(viewModel.isAccessibilityTrusted ? "已授权" : "未授权")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(viewModel.isAccessibilityTrusted ? .green : .orange)
                }

                if viewModel.isAccessibilityTrusted {
                    Text("已获得窗口追踪权限，悬浮胶囊会自动吸附在 Antigravity 窗口顶部。")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                } else {
                    Text("需要辅助功能权限以追踪 Antigravity 窗口坐标。若系统设置中已勾选但仍显示未授权（常见于重新编译覆盖后签名变化），请先在列表中选中 AntigravityHUD 点「-」移除再重新添加。")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Button("打开系统设置授权") {
                            viewModel.onRequestAccessibilityPermission?()
                        }
                        Button("重新检测") {
                            viewModel.onRecheckPermission?()
                        }
                    }
                }
            }
            .padding(6)
        } label: {
            Text("权限状态")
                .font(.system(size: 12, weight: .semibold))
        }
    }

    // MARK: - 模型分组额度详情

    private var quotaGroupsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                if let analysis = viewModel.analysis {
                    let groups = analysis.snapshot.groups.isEmpty
                        ? [ModelGroupQuota(
                            displayName: "Primary Quota",
                            weeklyRemainingPercent: analysis.snapshot.weeklyRemainingPercent,
                            weeklyResetSeconds: analysis.snapshot.weeklyResetSeconds,
                            fiveHourRemainingPercent: analysis.snapshot.fiveHourRemainingPercent,
                            fiveHourResetSeconds: analysis.snapshot.fiveHourResetSeconds
                        )]
                        : analysis.snapshot.groups

                    ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                        if index > 0 {
                            Divider()
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.displayName)
                                .font(.system(size: 13, weight: .semibold))

                            quotaRow(
                                title: "周额度剩余 (Weekly Limit)",
                                percent: group.weeklyRemainingPercent,
                                resetSeconds: group.weeklyResetSeconds,
                                tint: analysis.status.accentColor
                            )

                            quotaRow(
                                title: "5 小时窗口 (5h Limit)",
                                percent: group.fiveHourRemainingPercent,
                                resetSeconds: group.fiveHourResetSeconds,
                                tint: group.fiveHourRemainingPercent < 20 ? .red : .accentColor
                            )
                        }
                    }
                } else if let errorMsg = viewModel.fetchErrorMessage {
                    Text("未获取到额度数据（\(errorMsg)）")
                        .font(.system(size: 12))
                        .foregroundColor(.orange)
                } else {
                    Text("暂无额度数据")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            .padding(6)
        } label: {
            Text("模型额度详情")
                .font(.system(size: 12, weight: .semibold))
        }
    }

    private func quotaRow(title: String, percent: Double, resetSeconds: TimeInterval, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Text(String(format: "%.1f%%", percent))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            ProgressView(value: min(100, max(0, percent)), total: 100)
                .progressViewStyle(.linear)
                .tint(tint)
            Text("重置倒计时：\(formatCountdown(resetSeconds))")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .monospacedDigit()
        }
    }

    // MARK: - 智能配速分析

    private var paceAnalysisSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if let analysis = viewModel.analysis {
                    HStack {
                        metricTile(title: "可用配速 (R_avail)", value: String(format: "%.2f%%/h", analysis.availableRatePerHour))
                        Spacer()
                        metricTile(title: "当前基准 (R_base)", value: String(format: "%.2f%%/h", analysis.baselineRatePerHour))
                        Spacer()
                        metricTile(
                            title: "按此节奏可用",
                            value: String(format: "%.1f 天%@", analysis.estimatedDaysUntilDepletion, analysis.willLastUntilReset ? " (够用)" : " 后用完")
                        )
                    }

                    Text(analysis.status.adviceText)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(analysis.status.accentColor.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Text("等待分析...")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            .padding(6)
        } label: {
            Text("配速与省着用评估")
                .font(.system(size: 12, weight: .semibold))
        }
    }

    private func metricTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
        }
    }

    // MARK: - 订阅套餐

    @ViewBuilder
    private var planAndCreditsSection: some View {
        if let plan = viewModel.analysis?.snapshot.planInfo {
            GroupBox {
                HStack {
                    metricTile(title: "订阅等级", value: plan.tierName)
                    Spacer()
                    metricTile(title: "方案", value: plan.planName)
                }
                .padding(6)
            } label: {
                Text("订阅信息")
                    .font(.system(size: 12, weight: .semibold))
            }
        }
    }

    // MARK: - 单模型额度明细

    @ViewBuilder
    private var modelQuotasSection: some View {
        if let models = viewModel.analysis?.snapshot.modelQuotas, !models.isEmpty {
            GroupBox {
                DisclosureGroup("查看全部 \(models.count) 个模型 5h 额度状态") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(models.enumerated()), id: \.offset) { _, item in
                            HStack(spacing: 8) {
                                Text(item.label)
                                    .font(.system(size: 11))
                                    .lineLimit(1)
                                Spacer()
                                if let reset = item.resetSeconds {
                                    Text(formatCountdown(reset))
                                        .font(.system(size: 10))
                                        .foregroundColor(.secondary)
                                        .monospacedDigit()
                                }
                                Text(String(format: "%.0f%%", item.remainingPercent))
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundColor(item.remainingPercent < 20 ? .red : .primary)
                                    .frame(width: 38, alignment: .trailing)
                            }
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.system(size: 12, weight: .medium))
                .padding(6)
            } label: {
                Text("单模型额度明细")
                    .font(.system(size: 12, weight: .semibold))
            }
        }
    }

    // MARK: - 调试与快捷控制

    private var controlsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    // 方向十字键
                    VStack(spacing: 4) {
                        Button {
                            viewModel.nudgeOffset(dx: 0, dy: 5)
                        } label: {
                            Image(systemName: "arrow.up")
                                .frame(width: 28, height: 22)
                        }

                        HStack(spacing: 4) {
                            Button {
                                viewModel.nudgeOffset(dx: -10, dy: 0)
                            } label: {
                                Image(systemName: "arrow.left")
                                    .frame(width: 28, height: 22)
                            }
                            Button {
                                viewModel.nudgeOffset(dx: 0, dy: -5)
                            } label: {
                                Image(systemName: "arrow.down")
                                    .frame(width: 28, height: 22)
                            }
                            Button {
                                viewModel.nudgeOffset(dx: 10, dy: 0)
                            } label: {
                                Image(systemName: "arrow.right")
                                    .frame(width: 28, height: 22)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(format: "当前偏移：X %.0f pt，Y %.0f pt", viewModel.offsetX, viewModel.offsetY))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                        Text("点击方向键实时微调悬浮窗位置（左右每次 10pt，上下每次 5pt），满意后点击「保存固定」。")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            Button("保存固定") {
                                viewModel.saveOffset()
                            }
                            .buttonStyle(.borderedProminent)

                            Button("恢复默认") {
                                viewModel.resetOffset()
                            }

                            if viewModel.offsetSavedHint {
                                Text("✓ 已固定")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(.green)
                            }
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Toggle("开机自动启动", isOn: Binding(
                        get: { viewModel.launchAtLogin },
                        set: { newValue in
                            viewModel.setLaunchAtLogin(newValue)
                        }
                    ))
                    .font(.system(size: 12))

                    if let message = viewModel.launchAtLoginMessage {
                        HStack(spacing: 8) {
                            Text(message)
                                .font(.system(size: 11))
                                .foregroundColor(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                            if viewModel.launchAtLoginRequiresApproval {
                                Button("打开登录项设置") {
                                    viewModel.openLoginItemsSettings()
                                }
                                .font(.system(size: 11))
                            }
                        }
                    }
                }

                Toggle("始终显示悬浮胶囊（调试）", isOn: Binding(
                    get: { viewModel.alwaysShowHUD },
                    set: { newValue in
                        viewModel.alwaysShowHUD = newValue
                        viewModel.onAlwaysShowChanged?(newValue)
                    }
                ))
                .font(.system(size: 12))

                HStack {
                    Button("重置历史基准配速 (1.80%/h)") {
                        viewModel.resetBaselineRate()
                    }
                    Spacer()
                    Button("退出 AntigravityHUD") {
                        NSApp.terminate(nil)
                    }
                    .foregroundColor(.red)
                }
                .padding(.top, 2)
            }
            .padding(6)
        } label: {
            Text("常规与悬浮窗设置")
                .font(.system(size: 12, weight: .semibold))
        }
    }

    private func formatCountdown(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 {
            return "\(days)天 \(hours)小时 \(minutes)分"
        }
        return "\(hours)小时 \(minutes)分"
    }
}
