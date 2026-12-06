import Foundation

/// 加权时间配速计算引擎（区分工作日/周末并持久化动态基准速率）
final class PaceAnalyzer {
    static let defaultBaselineRate: Double = 1.5 // %/h（按周约 59.5 有效工时校准）

    private enum Keys {
        static let baselineRate = "AntigravityHUD.baselineRatePerHour"
        static let lastSampleDate = "AntigravityHUD.lastSampleDate"
        static let lastWeeklyPercent = "AntigravityHUD.lastWeeklyPercent"
    }

    private let userDefaults: UserDefaults
    private let calendar: Calendar

    init(userDefaults: UserDefaults = .standard, calendar: Calendar = .current) {
        self.userDefaults = userDefaults
        self.calendar = calendar
    }

    /// 获取当前持久化的历史基准消耗速率 (%/h)
    var baselineRatePerHour: Double {
        let stored = userDefaults.double(forKey: Keys.baselineRate)
        // 防止历史异常采样值（> 5.0%/h）污染配速评估
        if stored > 0 && stored <= 5.0 {
            return stored
        }
        return Self.defaultBaselineRate
    }

    /// 分析当前额度快照并输出配速建议
    func analyze(snapshot: QuotaSnapshot, now: Date = Date()) -> PaceAnalysis {
        updateBaselineIfNeeded(snapshot: snapshot, now: now)

        let effectiveHours = calculateEffectiveWorkHours(
            from: now,
            to: snapshot.weeklyResetDate
        )
        let safeHours = max(0.01, effectiveHours)
        let availableRate = snapshot.weeklyRemainingPercent / safeHours
        let baseline = baselineRatePerHour

        let status: PaceStatus
        if availableRate < 0.8 * baseline || snapshot.fiveHourRemainingPercent < 20.0 {
            status = .conserve
        } else if availableRate >= baseline {
            status = .comfortable
        } else {
            status = .moderate
        }

        let estimatedDays = estimateDaysUntilDepletion(
            remainingPercent: snapshot.weeklyRemainingPercent,
            ratePerWorkHour: baseline,
            from: now
        )
        let resetDays = max(0, snapshot.weeklyResetDate.timeIntervalSince(now) / 86400.0)

        return PaceAnalysis(
            status: status,
            effectiveWorkHours: effectiveHours,
            availableRatePerHour: availableRate,
            baselineRatePerHour: baseline,
            estimatedDaysUntilDepletion: estimatedDays,
            willLastUntilReset: estimatedDays >= resetDays,
            snapshot: snapshot
        )
    }

    /// 计算从 `start` 到 `end` 的有效剩余工作时长 T_work
    /// - 周一至周五 09:30 - 20:00：权重 = 1.0（每天 10.5 小时）
    /// - 周一至周五其余时段：权重 = 0.0
    /// - 周六、周日全天：每小时权重 = 3.5/24（每天约 3.5 小时）
    func calculateEffectiveWorkHours(from start: Date, to end: Date) -> Double {
        guard end > start else { return 0 }

        var total: Double = 0
        var cursor = start
        let stepSize: TimeInterval = 1800 // 30 分钟步进，精确对齐 09:30

        while cursor < end {
            let step = min(stepSize, end.timeIntervalSince(cursor))
            let hours = step / 3600.0
            total += weight(for: cursor) * hours
            cursor = cursor.addingTimeInterval(step)
        }

        return total
    }

    /// 按当前基准消耗速率与作息节奏，推算剩余额度几天后用完
    func estimateDaysUntilDepletion(
        remainingPercent: Double,
        ratePerWorkHour: Double,
        from start: Date
    ) -> Double {
        guard remainingPercent > 0, ratePerWorkHour > 0 else { return 0 }

        var remaining = remainingPercent
        var cursor = start
        let stepSize: TimeInterval = 1800 // 30 分钟
        let maxHorizon: TimeInterval = 30 * 86400

        while cursor.timeIntervalSince(start) < maxHorizon {
            let w = weight(for: cursor)
            let consumed = ratePerWorkHour * w * (stepSize / 3600.0)
            if consumed > 0, remaining <= consumed {
                let fraction = remaining / consumed
                let elapsed = cursor.timeIntervalSince(start) + stepSize * fraction
                return elapsed / 86400.0
            }
            remaining -= consumed
            cursor = cursor.addingTimeInterval(stepSize)
        }

        return 30.0
    }

    /// 返回指定时间点对应的小时权重
    func weight(for date: Date) -> Double {
        let weekday = calendar.component(.weekday, from: date)
        // Calendar.weekday: 1 = Sunday, 7 = Saturday；周末每天按 3.5 小时工作折算
        if weekday == 1 || weekday == 7 {
            return 3.5 / 24.0
        }

        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        let minuteOfDay = hour * 60 + minute
        if minuteOfDay >= (9 * 60 + 30) && minuteOfDay < (20 * 60) {
            return 1.0
        }
        return 0.0
    }

    /// 根据真实消耗样本动态平滑更新 R_base
    func updateBaselineIfNeeded(snapshot: QuotaSnapshot, now: Date = Date()) {
        defer {
            userDefaults.set(now.timeIntervalSince1970, forKey: Keys.lastSampleDate)
            userDefaults.set(snapshot.weeklyRemainingPercent, forKey: Keys.lastWeeklyPercent)
        }

        let lastTimestamp = userDefaults.double(forKey: Keys.lastSampleDate)
        guard lastTimestamp > 0 else { return }

        let lastDate = Date(timeIntervalSince1970: lastTimestamp)
        let elapsedSeconds = now.timeIntervalSince(lastDate)
        // 至少间隔 5 分钟再统计有效速率，避免短时间抖动
        guard elapsedSeconds >= 300 else { return }

        let lastPercent = userDefaults.double(forKey: Keys.lastWeeklyPercent)
        let consumed = lastPercent - snapshot.weeklyRemainingPercent
        // 若额度增加（说明已重置），跳过本次速率统计
        guard consumed > 0 else { return }

        // 必须累积至少 0.25 有效工时（15 分钟工作日工作时间）才更新基准速率，避免非工作时段/周末除以极小工时导致速率暴涨
        let effectiveElapsed = calculateEffectiveWorkHours(from: lastDate, to: now)
        guard effectiveElapsed >= 0.25 else { return }

        let observedRate = consumed / effectiveElapsed
        let clampedObserved = min(5.0, max(0.5, observedRate))

        let currentBase = baselineRatePerHour
        let alpha = 0.15
        let updatedBase = (1.0 - alpha) * currentBase + alpha * clampedObserved
        userDefaults.set(updatedBase, forKey: Keys.baselineRate)
    }

    /// 重置本地持久化基准（用于测试或用户重置）
    func resetBaseline() {
        userDefaults.removeObject(forKey: Keys.baselineRate)
        userDefaults.removeObject(forKey: Keys.lastSampleDate)
        userDefaults.removeObject(forKey: Keys.lastWeeklyPercent)
    }
}
