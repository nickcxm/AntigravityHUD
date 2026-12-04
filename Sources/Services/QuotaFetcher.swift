import Foundation

/// 额度数据提供者协议
protocol QuotaProviding {
    func fetchQuota() async throws -> QuotaSnapshot
}

/// 探测到的本地 Antigravity 进程信息
struct AntigravityProcessInfo: Equatable {
    let pid: Int32
    let commandLine: String
    let csrfToken: String?
    let listeningPorts: [Int]
}

enum QuotaFetcherError: Error, LocalizedError {
    case processNotFound
    case noListeningPorts(pid: Int32)
    case endpointUnavailable
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .processNotFound:
            return "未检测到运行中的 Antigravity Language Server 进程"
        case .noListeningPorts(let pid):
            return "进程 \(pid) 未监听任何本地 TCP 端口"
        case .endpointUnavailable:
            return "无法从本地端口读取 Antigravity 额度接口"
        case .invalidResponse:
            return "额度接口返回格式无法解析"
        }
    }
}

/// 忽略 localhost 自签名证书的 URLSession 代理
private final class LocalhostTrustDelegate: NSObject, URLSessionDelegate {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let host = challenge.protectionSpace.host.lowercased()
        let isLocalhost = host == "localhost" || host == "127.0.0.1" || host == "::1"
        if isLocalhost,
           challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

/// 本地 Antigravity 进程探测与额度抓取器
final class QuotaFetcher: QuotaProviding {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.0
        config.timeoutIntervalForResource = 5.0
        self.session = URLSession(configuration: config, delegate: LocalhostTrustDelegate(), delegateQueue: nil)
    }

    /// 探测真实 Antigravity 进程并请求本地接口（获取不到直接抛出错误，不再降级为 Mock）
    func fetchQuota() async throws -> QuotaSnapshot {
        guard let processInfo = discoverAntigravityProcess() else {
            throw QuotaFetcherError.processNotFound
        }

        guard !processInfo.listeningPorts.isEmpty else {
            throw QuotaFetcherError.noListeningPorts(pid: processInfo.pid)
        }

        for port in processInfo.listeningPorts {
            if let snapshot = try? await queryQuotaEndpoints(port: port, processInfo: processInfo) {
                return snapshot
            }
        }

        throw QuotaFetcherError.endpointUnavailable
    }

    // MARK: - 进程与端口探测

    func discoverAntigravityProcess() -> AntigravityProcessInfo? {
        // 1. 优先从 ~/.gemini/antigravity/daemon/*.json 读取 hub 守护进程信息（含 httpPort/httpsPort/csrfToken/pid）
        if let daemonInfo = discoverFromDaemonMetadata() {
            return daemonInfo
        }

        // 2. 兜底通过 ps + lsof 探测命令行参数与监听端口
        guard let psOutput = runShell("/bin/ps", arguments: ["-axo", "pid=,command="]) else {
            return nil
        }

        let lines = psOutput.split(separator: "\n")
        var candidates: [(pid: Int32, command: String, priority: Int)] = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            let command = String(parts[1])
            let lower = command.lowercased()

            // 优先匹配 Antigravity 的 language_server 守护进程
            if lower.contains("language_server") && lower.contains("antigravity") {
                candidates.append((pid, command, 0))
            } else if lower.contains("antigravity") && (lower.contains("--https_server_port") || lower.contains("csrf_token")) {
                candidates.append((pid, command, 1))
            }
        }

        candidates.sort { $0.priority < $1.priority }

        for candidate in candidates {
            let ports = discoverListeningPorts(for: candidate.pid)
            if !ports.isEmpty {
                let token = extractAuthToken(from: candidate.command)
                return AntigravityProcessInfo(
                    pid: candidate.pid,
                    commandLine: candidate.command,
                    csrfToken: token,
                    listeningPorts: ports
                )
            }
        }

        if let first = candidates.first {
            return AntigravityProcessInfo(
                pid: first.pid,
                commandLine: first.command,
                csrfToken: extractAuthToken(from: first.command),
                listeningPorts: []
            )
        }

        return nil
    }

    private func discoverFromDaemonMetadata() -> AntigravityProcessInfo? {
        let daemonDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/daemon", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: daemonDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let jsonFiles = files
            .filter { $0.pathExtension == "json" }
            .sorted { lhs, rhs in
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lDate > rDate
            }

        for file in jsonFiles {
            guard let data = try? Data(contentsOf: file),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pidInt = obj["pid"] as? Int,
                  let csrfToken = obj["csrfToken"] as? String,
                  !csrfToken.isEmpty else {
                continue
            }

            let pid = Int32(pidInt)
            // 验证进程仍在运行
            guard kill(pid, 0) == 0 else { continue }

            var ports: [Int] = []
            if let httpPort = obj["httpPort"] as? Int, httpPort > 0 {
                ports.append(httpPort)
            }
            if let httpsPort = obj["httpsPort"] as? Int, httpsPort > 0, !ports.contains(httpsPort) {
                ports.append(httpsPort)
            }
            guard !ports.isEmpty else { continue }

            return AntigravityProcessInfo(
                pid: pid,
                commandLine: file.path,
                csrfToken: csrfToken,
                listeningPorts: ports
            )
        }
        return nil
    }

    func discoverListeningPorts(for pid: Int32) -> [Int] {
        guard let lsofOutput = runShell(
            "/usr/sbin/lsof",
            arguments: ["-p", "\(pid)", "-a", "-iTCP", "-sTCP:LISTEN", "-n", "-P"]
        ) else {
            return []
        }

        var ports: [Int] = []
        for line in lsofOutput.split(separator: "\n") {
            let str = String(line)
            guard str.contains("(LISTEN)") else { continue }
            // 匹配 127.0.0.1:PORT、[::1]:PORT 或 *:PORT
            if let range = str.range(of: #"(?:127\.0\.0\.1|\[::1\]|\*):(\d+)\s+\(LISTEN\)"#, options: .regularExpression) {
                let matched = String(str[range])
                if let colonIdx = matched.lastIndex(of: ":"),
                   let spaceIdx = matched.firstIndex(of: " ") {
                    let portStr = String(matched[matched.index(after: colonIdx)..<spaceIdx])
                    if let port = Int(portStr), !ports.contains(port) {
                        ports.append(port)
                    }
                }
            }
        }
        return ports
    }

    func extractAuthToken(from commandLine: String) -> String? {
        let patterns = [
            #"--csrf_token(?:=|\s+)([^\s]+)"#,
            #"--extension_server_csrf_token(?:=|\s+)([^\s]+)"#,
            #"--auth_token(?:=|\s+)([^\s]+)"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []),
               let match = regex.firstMatch(in: commandLine, range: NSRange(commandLine.startIndex..., in: commandLine)),
               match.numberOfRanges > 1,
               let range = Range(match.range(at: 1), in: commandLine) {
                return String(commandLine[range])
            }
        }
        return nil
    }

    func queryQuotaEndpoints(port: Int, processInfo: AntigravityProcessInfo) async throws -> QuotaSnapshot? {
        let schemes = ["http", "https"]
        let paths = [
            "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary",
            "/exa.language_server_pb.LanguageServerService/GetUserStatus",
            "/exa.seat_management_pb.SeatManagementService/GetUserStatus",
            "/api/quota",
            "/status"
        ]

        for scheme in schemes {
            for path in paths {
                guard let url = URL(string: "\(scheme)://127.0.0.1:\(port)\(path)") else { continue }
                var request = URLRequest(url: url)
                request.httpMethod = path.contains("Service/") ? "POST" : "GET"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                if let token = processInfo.csrfToken {
                    request.setValue(token, forHTTPHeaderField: "x-codeium-csrf-token")
                    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                }
                if request.httpMethod == "POST" {
                    request.httpBody = Data("{}".utf8)
                }

                do {
                    let (data, response) = try await session.data(for: request)
                    guard let http = response as? HTTPURLResponse,
                          (200..<300).contains(http.statusCode),
                          !data.isEmpty else {
                        continue
                    }

                    if let snapshot = parseQuotaResponse(data: data, pid: processInfo.pid, port: port) {
                        if path.contains("RetrieveUserQuotaSummary"),
                           let extra = await fetchUserStatusExtras(scheme: scheme, port: port, processInfo: processInfo) {
                            return QuotaSnapshot(
                                weeklyRemainingPercent: snapshot.weeklyRemainingPercent,
                                weeklyResetSeconds: snapshot.weeklyResetSeconds,
                                fiveHourRemainingPercent: snapshot.fiveHourRemainingPercent,
                                fiveHourResetSeconds: snapshot.fiveHourResetSeconds,
                                groups: snapshot.groups,
                                planInfo: extra.planInfo,
                                modelQuotas: extra.modelQuotas,
                                fetchedAt: snapshot.fetchedAt,
                                serverPID: snapshot.serverPID,
                                serverPort: snapshot.serverPort
                            )
                        }
                        return snapshot
                    }
                } catch {
                    continue
                }
            }
        }
        return nil
    }

    private func fetchUserStatusExtras(
        scheme: String,
        port: Int,
        processInfo: AntigravityProcessInfo
    ) async -> (planInfo: PlanCreditsInfo?, modelQuotas: [ModelQuotaItem])? {
        guard let url = URL(string: "\(scheme)://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService/GetUserStatus") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = processInfo.csrfToken {
            request.setValue(token, forHTTPHeaderField: "x-codeium-csrf-token")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = Data("{}".utf8)

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let userStatus = json["userStatus"] as? [String: Any] else {
            return nil
        }

        let userTier = userStatus["userTier"] as? [String: Any]
        let planStatus = userStatus["planStatus"] as? [String: Any]
        let planInfoDict = planStatus?["planInfo"] as? [String: Any]

        let tierName = (userTier?["name"] as? String) ?? ""
        let planName = (planInfoDict?["planName"] as? String) ?? ""
        let planCredits: PlanCreditsInfo?
        if !tierName.isEmpty || !planName.isEmpty {
            planCredits = PlanCreditsInfo(
                tierName: tierName.isEmpty ? "Unknown" : tierName,
                planName: planName.isEmpty ? "Unknown" : planName
            )
        } else {
            planCredits = nil
        }

        var models: [ModelQuotaItem] = []
        if let cascadeData = userStatus["cascadeModelConfigData"] as? [String: Any],
           let configs = cascadeData["clientModelConfigs"] as? [[String: Any]] {
            let now = Date()
            let isoFractional = ISO8601DateFormatter()
            isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let isoBasic = ISO8601DateFormatter()

            for config in configs {
                guard let label = config["label"] as? String,
                      let quotaInfo = config["quotaInfo"] as? [String: Any],
                      let fraction = quotaInfo["remainingFraction"] as? Double else {
                    continue
                }
                var resetSec: TimeInterval?
                if let resetStr = quotaInfo["resetTime"] as? String,
                   let date = isoFractional.date(from: resetStr) ?? isoBasic.date(from: resetStr) {
                    resetSec = max(0, date.timeIntervalSince(now))
                }
                models.append(
                    ModelQuotaItem(
                        label: label,
                        remainingPercent: clampPercent(fraction * 100.0),
                        resetSeconds: resetSec
                    )
                )
            }
        }

        return (planCredits, models)
    }

    func parseQuotaResponse(data: Data, pid: Int32, port: Int) -> QuotaSnapshot? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        // 形态 0：RetrieveUserQuotaSummary 响应结构 (response.groups)
        if let responseObj = json["response"] as? [String: Any],
           let rawGroups = responseObj["groups"] as? [[String: Any]] {
            let now = Date()
            let isoFractional = ISO8601DateFormatter()
            isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let isoBasic = ISO8601DateFormatter()

            var parsedGroups: [ModelGroupQuota] = []
            for group in rawGroups {
                let displayName = (group["displayName"] as? String) ?? "Models"
                guard let buckets = group["buckets"] as? [[String: Any]] else { continue }

                var weeklyPct: Double = 100.0
                var weeklyReset: TimeInterval = 7 * 24 * 3600
                var fiveHourPct: Double = 100.0
                var fiveHourReset: TimeInterval = 5 * 3600

                for bucket in buckets {
                    let window = (bucket["window"] as? String)?.lowercased() ?? ""
                    let bucketId = (bucket["bucketId"] as? String)?.lowercased() ?? ""
                    let fraction = (bucket["remainingFraction"] as? Double) ?? 1.0
                    let percent = clampPercent(fraction * 100.0)

                    var resetSeconds: TimeInterval?
                    if let resetStr = bucket["resetTime"] as? String,
                       let resetDate = isoFractional.date(from: resetStr) ?? isoBasic.date(from: resetStr) {
                        resetSeconds = max(0, resetDate.timeIntervalSince(now))
                    }

                    if window == "weekly" || bucketId.contains("weekly") {
                        weeklyPct = percent
                        if let sec = resetSeconds { weeklyReset = sec }
                    } else if window == "5h" || bucketId.contains("5h") {
                        fiveHourPct = percent
                        if let sec = resetSeconds { fiveHourReset = sec }
                    }
                }

                parsedGroups.append(
                    ModelGroupQuota(
                        displayName: displayName,
                        weeklyRemainingPercent: weeklyPct,
                        weeklyResetSeconds: weeklyReset,
                        fiveHourRemainingPercent: fiveHourPct,
                        fiveHourResetSeconds: fiveHourReset
                    )
                )
            }

            if let primary = parsedGroups.first(where: { $0.displayName.lowercased().contains("gemini") }) ?? parsedGroups.first {
                return QuotaSnapshot(
                    weeklyRemainingPercent: primary.weeklyRemainingPercent,
                    weeklyResetSeconds: primary.weeklyResetSeconds,
                    fiveHourRemainingPercent: primary.fiveHourRemainingPercent,
                    fiveHourResetSeconds: primary.fiveHourResetSeconds,
                    groups: parsedGroups,
                    fetchedAt: now,
                    serverPID: pid,
                    serverPort: port
                )
            }
        }

        // 形态 1：直接包含 weeklyRemainingPercent / fiveHourRemainingPercent
        if let weeklyPct = extractDouble(json, keys: ["weeklyRemainingPercent", "weekly_remaining_percent", "weeklyLimitRemaining"]) {
            let weeklyReset = extractDouble(json, keys: ["weeklyResetSeconds", "weekly_reset_seconds"]) ?? (7 * 24 * 3600)
            let fiveHourPct = extractDouble(json, keys: ["fiveHourRemainingPercent", "five_hour_remaining_percent", "fiveHourLimitRemaining"]) ?? weeklyPct
            let fiveHourReset = extractDouble(json, keys: ["fiveHourResetSeconds", "five_hour_reset_seconds"]) ?? (5 * 3600)

            return QuotaSnapshot(
                weeklyRemainingPercent: clampPercent(weeklyPct),
                weeklyResetSeconds: max(0, weeklyReset),
                fiveHourRemainingPercent: clampPercent(fiveHourPct),
                fiveHourResetSeconds: max(0, fiveHourReset),
                fetchedAt: Date(),
                serverPID: pid,
                serverPort: port
            )
        }

        // 形态 2：Antigravity / Codeium userStatus 结构
        let statusObj = (json["userStatus"] as? [String: Any]) ?? json
        if let cascadeData = statusObj["cascadeModelConfigData"] as? [String: Any],
           let configs = cascadeData["clientModelConfigs"] as? [[String: Any]] {
            var fractions: [Double] = []
            var resetTimes: [Date] = []

            let isoFormatter = ISO8601DateFormatter()
            isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let fallbackFormatter = ISO8601DateFormatter()

            for config in configs {
                guard let quotaInfo = config["quotaInfo"] as? [String: Any] else { continue }
                if let remainingFraction = quotaInfo["remainingFraction"] as? Double {
                    fractions.append(remainingFraction * 100.0)
                }
                if let resetTimeStr = quotaInfo["resetTime"] as? String,
                   let date = isoFormatter.date(from: resetTimeStr) ?? fallbackFormatter.date(from: resetTimeStr) {
                    resetTimes.append(date)
                }
            }

            if !fractions.isEmpty {
                let minFraction = fractions.min() ?? 100.0
                let avgFraction = fractions.reduce(0, +) / Double(fractions.count)
                let now = Date()
                let nearestReset = resetTimes.map { max(0, $0.timeIntervalSince(now)) }.min() ?? (5 * 3600)
                let farthestReset = resetTimes.map { max(0, $0.timeIntervalSince(now)) }.max() ?? (7 * 24 * 3600)

                return QuotaSnapshot(
                    weeklyRemainingPercent: clampPercent(avgFraction),
                    weeklyResetSeconds: farthestReset,
                    fiveHourRemainingPercent: clampPercent(minFraction),
                    fiveHourResetSeconds: nearestReset,
                    fetchedAt: now,
                    serverPID: pid,
                    serverPort: port
                )
            }
        }

        return nil
    }

    // MARK: - Helpers

    private func extractDouble(_ dict: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            if let value = dict[key] as? Double { return value }
            if let value = dict[key] as? Int { return Double(value) }
            if let value = dict[key] as? String, let parsed = Double(value) { return parsed }
        }
        return nil
    }

    private func clampPercent(_ value: Double) -> Double {
        min(100.0, max(0.0, value))
    }

    private func runShell(_ launchPath: String, arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
