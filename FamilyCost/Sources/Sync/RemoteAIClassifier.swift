import Foundation

/// Privacy-first sanitized AI category refiner backed by the user's own ZSpace Z4S NAS (/v1/ai/classify).
/// Sends ONLY merchant name + payment channel (NEVER amounts, card numbers, balances, or raw SMS text).
actor RemoteAIClassifier {
    static let shared = RemoteAIClassifier()
    private static let kEnabled = "fc_ai_classify_enabled_v1"

    static let allowedExpenseCategories: [String] = [
        "dining", "groceries", "utilities", "transport", "shopping",
        "housing", "medical", "entertainment", "telecom", "other_expense"
    ]

    static let genericMerchants: Set<String> = [
        "微信支付", "微信支付消费", "支付宝", "支付宝消费", "财付通",
        "银行卡", "银行卡消费", "招商银行消费", "工商银行消费", "建设银行消费",
        "农业银行消费", "中国银行消费", "未知商户", "applepay消费", "其他支出"
    ]

    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 8
        cfg.allowsCellularAccess = true
        self.session = URLSession(configuration: cfg)
    }

    nonisolated static var isEnabled: Bool {
        get {
            let store = UserDefaults(suiteName: DatabaseManager.appGroupID) ?? .standard
            if store.object(forKey: kEnabled) == nil { return true }
            return store.bool(forKey: kEnabled)
        }
        set {
            let store = UserDefaults(suiteName: DatabaseManager.appGroupID) ?? .standard
            store.set(newValue, forKey: kEnabled)
        }
    }

    nonisolated static func isGenericMerchant(_ merchant: String) -> Bool {
        let key = BillResolver.normalizeMerchantKey(merchant)
        return key.count < 2 || genericMerchants.contains(key)
    }

    private struct ClassifyRequest: Encodable {
        let merchant: String
        let channel: String
        let allowed: [String]
    }

    private struct ClassifyResponse: Decodable {
        let ok: Bool?
        let configured: Bool?
        let category: String?
        let reason: String?
    }

    func classifyMerchant(merchant: String, channel: String) async -> (category: String?, detail: String) {
        guard Self.isEnabled else {
            return (nil, "AI 分类开关已关闭")
        }
        guard !Self.isGenericMerchant(merchant) else {
            return (nil, "通用渠道词不调用 AI")
        }
        let cfg = RemoteCloudSyncManager.shared.loadConfig()
        guard cfg.syncMode.usesNAS, cfg.provider == .customHTTP,
              !cfg.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (nil, "未配置极空间 NAS 地址，已使用本地规则")
        }

        let base = cfg.endpointURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/v1/ai/classify") else {
            return (nil, "NAS 地址格式无效")
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !cfg.apiKey.isEmpty {
            req.setValue(cfg.apiKey, forHTTPHeaderField: "X-API-Key")
        }

        let payload = ClassifyRequest(
            merchant: String(merchant.prefix(40)),
            channel: String(channel.prefix(20)),
            allowed: Self.allowedExpenseCategories
        )
        guard let body = try? JSONEncoder().encode(payload) else {
            return (nil, "序列化失败")
        }
        req.httpBody = body

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return (nil, "家庭服务器未响应") }
            switch http.statusCode {
            case 200...299: break
            case 401, 403: return (nil, "家庭服务器验证失败，请检查同步密钥")
            case 404: return (nil, "家庭服务器尚未提供智能分类，请更新服务")
            default: return (nil, "家庭服务器暂时不可用（\(http.statusCode)）")
            }
            let decoded = try JSONDecoder().decode(ClassifyResponse.self, from: data)
            if decoded.configured == false {
                return (nil, "极空间尚未配置 AI_API_KEY，已安全降级为纯本地规则")
            }
            if let reason = decoded.reason {
                switch reason {
                case "upstream_http_401", "upstream_http_403":
                    return (nil, "百炼授权失败，请检查密钥和模型权限")
                case "upstream_http_404":
                    return (nil, "模型或接口不可用，请检查服务器上的模型名称和地址")
                case "upstream_http_429":
                    return (nil, "百炼调用受限，请检查额度或稍后重试")
                case "timeout_or_parse_error":
                    return (nil, "模型超时或返回格式异常，请稍后重试")
                default:
                    if reason.hasPrefix("upstream_http_") { return (nil, "模型服务异常（\(reason.suffix(3))）") }
                }
            }
            if let cat = decoded.category,
               cat != "other_expense",
               Self.allowedExpenseCategories.contains(cat) {
                return (cat, "已通过通义千问脱敏 AI 识别为「\(BillCategory.find(cat).name)」")
            }
            return (nil, "AI 未给出更细分类，保持本地结果")
        } catch {
            return (nil, "AI 分类超时或不可达，已安全降级为本地规则")
        }
    }

    func interpret(_ text: String) async throws -> String {
        let cfg = RemoteCloudSyncManager.shared.loadConfig()
        guard Self.isEnabled, cfg.syncMode.usesNAS, cfg.provider == .customHTTP, cfg.isConfigured,
              let url = URL(string: cfg.endpointURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/v1/ai/query")
        else { throw LedgerError("请先开启智能分类并连接家庭服务器，或直接使用本机查账。") }
        guard text.utf16.count <= 120, text.range(of: #"[0-9]{4,}"#, options: .regularExpression) == nil else {
            throw LedgerError("请缩短问题并移除连续数字，或使用本机查账。")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(cfg.apiKey, forHTTPHeaderField: "X-API-Key")
        req.httpBody = try JSONEncoder().encode(["text": text])
        let (data, response) = try await session.data(for: req)
        struct Criteria: Decodable { let period: String; let type: String; let term: String }
        if (response as? HTTPURLResponse)?.statusCode == 404 {
            throw LedgerError("家庭服务器尚未更新，可直接使用本机查账。")
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let reply = try? JSONDecoder().decode(Criteria.self, from: data),
              ["今天","昨天","本周","上周","本月","上月","今年","去年"].contains(reply.period),
              ["支出","收入"].contains(reply.type), reply.term.count <= 24 else {
            throw LedgerError("无法识别查询条件，请调整问法。")
        }
        return reply.period + reply.term + reply.type
    }

    func review(shares: [String:Int], purpose: String = "month") async -> String {
        let cfg = RemoteCloudSyncManager.shared.loadConfig()
        guard Self.isEnabled, cfg.syncMode.usesNAS, cfg.provider == .customHTTP,
              let url = URL(string: cfg.endpointURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/v1/ai/review")
        else { return "云端解读未开启，已保留本机月报。" }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !cfg.apiKey.isEmpty { request.setValue(cfg.apiKey, forHTTPHeaderField: "X-API-Key") }
        do {
            struct Body: Encodable { let shares: [String:Int]; let purpose: String }
            request.httpBody = try JSONEncoder().encode(Body(shares: BillCategory.reviewGroups(shares), purpose: purpose))
            let (data, response) = try await session.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 404 { return "NAS 服务暂不支持月报解读，请更新服务。已显示本机月报。" }
            struct Reply: Decodable { let review: String; let purpose: String? }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return "云端解读暂时不可用，已保留本机月报。" }
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard purpose == "month" || reply.purpose == purpose else { return "NAS 服务尚未支持此分析，请更新服务文件。本机统计仍可使用。" }
            return reply.review
        } catch { return "云端解读失败，已保留本机月报。" }
    }

    /// Post-save background refinement: only runs when local rules fell back to "other_expense".
    /// Strictly checks categoryRevision == 0 so it never overwrites a user's manual edit or creates duplicates.
    func refineTransactionIfNeeded(_ tx: TransactionRecord, channel: String) async {
        guard tx.type == .expense, tx.categoryId == "other_expense", tx.duplicateOf == nil, tx.categoryRevision == 0 else { return }
        let (picked, _) = await classifyMerchant(merchant: tx.merchant, channel: channel)
        guard let categoryId = picked else { return }
        if let updated = try? DatabaseManager.shared.applyAICategoryIfUnedited(id: tx.id, categoryId: categoryId) {
            if updated.ledgerId == DatabaseManager.familyLedgerID {
                await RemoteCloudSyncManager.shared.syncNow(reason: "AI补充分类")
            }
            await MainActor.run {
                NotificationCenter.default.post(name: .familyCostDataDidChange, object: nil)
            }
        }
    }
}
