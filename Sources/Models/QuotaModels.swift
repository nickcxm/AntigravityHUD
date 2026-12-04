import Foundation
import SwiftUI

/// 模型分组额度（例如 Gemini Models / Claude and GPT models）
struct ModelGroupQuota: Codable, Equatable {
    let displayName: String
    let weeklyRemainingPercent: Double
    let weeklyResetSeconds: TimeInterval
    let fiveHourRemainingPercent: Double
    let fiveHourResetSeconds: TimeInterval
}

/// 订阅套餐信息
struct PlanCreditsInfo: Codable, Equatable {
    let tierName: String
    let planName: String
}

/// 单个模型额度状态
struct ModelQuotaItem: Codable, Equatable {
    let label: String
    let remainingPercent: Double
    let resetSeconds: TimeInterval?
}

/// 原始额度快照
struct QuotaSnapshot: Codable, Equatable {
    let weeklyRemainingPercent: Double
    let weeklyResetSeconds: TimeInterval
    let fiveHourRemainingPercent: Double
    let fiveHourResetSeconds: TimeInterval
    let groups: [ModelGroupQuota]
    let planInfo: PlanCreditsInfo?
    let modelQuotas: [ModelQuotaItem]
    let fetchedAt: Date
    let serverPID: Int32?
    let serverPort: Int?

    init(
        weeklyRemainingPercent: Double,
        weeklyResetSeconds: TimeInterval,
        fiveHourRemainingPercent: Double,
        fiveHourResetSeconds: TimeInterval,
        groups: [ModelGroupQuota] = [],
        planInfo: PlanCreditsInfo? = nil,
        modelQuotas: [ModelQuotaItem] = [],
        fetchedAt: Date,
        serverPID: Int32?,
        serverPort: Int?
    ) {
        self.weeklyRemainingPercent = weeklyRemainingPercent
        self.weeklyResetSeconds = weeklyResetSeconds
        self.fiveHourRemainingPercent = fiveHourRemainingPercent
        self.fiveHourResetSeconds = fiveHourResetSeconds
        self.groups = groups
        self.planInfo = planInfo
        self.modelQuotas = modelQuotas
        self.fetchedAt = fetchedAt
        self.serverPID = serverPID
        self.serverPort = serverPort
    }

    var weeklyResetDate: Date {
        fetchedAt.addingTimeInterval(max(0, weeklyResetSeconds))
    }

    var fiveHourResetDate: Date {
        fetchedAt.addingTimeInterval(max(0, fiveHourResetSeconds))
    }
}

/// 配速预警等级
enum PaceStatus: String, CaseIterable, Equatable {
    case comfortable
    case moderate
    case conserve

    var emoji: String {
        switch self {
        case .comfortable: return "🟢"
        case .moderate: return "🟡"
        case .conserve: return "🔴"
        }
    }

    var shortLabel: String {
        switch self {
        case .comfortable: return "余裕"
        case .moderate: return "注意"
        case .conserve: return "省着用"
        }
    }

    var accentColor: Color {
        switch self {
        case .comfortable: return .green
        case .moderate: return .yellow
        case .conserve: return .red
        }
    }

    var adviceText: String {
        switch self {
        case .comfortable:
            return "配速充裕，可正常使用主力模型输出。"
        case .moderate:
            return "余量适中，建议控制长上下文对话轮数。"
        case .conserve:
            return "额度偏紧，简单任务建议切换轻量模型（如 Gemini 4 Hydrogen）。"
        }
    }
}

/// 配速分析结果
struct PaceAnalysis: Equatable {
    let status: PaceStatus
    let effectiveWorkHours: Double
    let availableRatePerHour: Double
    let baselineRatePerHour: Double
    /// 按当前基准速率与作息节奏，预计几天后用完本周额度
    let estimatedDaysUntilDepletion: Double
    /// 是否能撑到本周额度重置
    let willLastUntilReset: Bool
    let snapshot: QuotaSnapshot
}
