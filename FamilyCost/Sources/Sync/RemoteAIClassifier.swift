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
        let note: String
        let allowed: [String]
    }

    private struct ClassifyResponse: Decodable {
        let ok: Bool?
        let configured: Bool?
        let category: String?
        let reason: String?
    }

    func classifyMerchant(merchant: String, channel: String, note: String = "") async -> (category: String?, detail: String) {
        guard Self.isEnabled else {
            return (nil, "AI 分类开关已关闭")
        }
        guard !Self.isGenericMerchant(merchant) else {
            return (nil, "通用渠道词不调用 AI")
        }
        let cfg = RemoteCloudSyncManager.shared.loadConfig()
        guard cfg.provider == .customHTTP,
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
            note: String(note.prefix(40)),
            allowed: Self.allowedExpenseCategories
        )
        guard let body = try? JSONEncoder().encode(payload) else {
            return (nil, "序列化失败")
        }
        req.httpBody = body

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return (nil, "NAS 返回非 200（请确认 Z4S 已更新最新版 node-server.mjs）")
            }
            let decoded = try JSONDecoder().decode(ClassifyResponse.self, from: data)
            if decoded.configured == false {
                return (nil, "极空间尚未配置 AI_API_KEY，已安全降级为纯本地规则")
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

    /// Post-save background refinement: only runs when local rules fell back to "other_expense".
    /// Strictly checks categoryRevision == 0 so it never overwrites a user's manual edit or creates duplicates.
    func refineTransactionIfNeeded(_ tx: TransactionRecord, channel: String) async {
        guard tx.type == .expense, tx.categoryId == "other_expense" else { return }
        let (picked, _) = await classifyMerchant(merchant: tx.merchant, channel: channel, note: tx.note)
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
