import Foundation

struct ResolvedBill {
    let record: TransactionRecord
    let matchedAccount: Account?
    let routingReason: String
}

enum BillResolver {
    private static let familyHeuristicKeywords = [
        "山姆", "盒马", "叮咚", "美团买菜", "朴朴", "永辉", "大润发", "物美", "超市", "菜市场",
        "国家电网", "电费", "水费", "燃气", "物业", "宽带", "房贷", "房租", "宜家", "母婴", "药房"
    ]

    private static let categoryRules: [(categoryId: String, keywords: [String])] = [
        ("groceries", ["山姆", "盒马", "叮咚", "朴朴", "买菜", "永辉", "大润发", "超市", "便利店", "水果", "生鲜"]),
        ("dining", ["瑞幸", "星巴克", "霸王茶姬", "喜茶", "麦当劳", "肯德基", "美团外卖", "饿了么", "餐饮", "火锅", "烧烤", "面馆", "食堂", "咖啡"]),
        ("utilities", ["国家电网", "电费", "水费", "燃气", "物业", "暖气"]),
        ("transport", ["滴滴", "高德打车", "地铁", "公交", "铁路", "12306", "中石化", "中石油", "加油", "充电", "停车", "ETC"]),
        ("housing", ["房贷", "房租", "链家", "自如", "贝壳"]),
        ("medical", ["医院", "诊所", "药房", "大药房", "体检", "牙科"]),
        ("telecom", ["中国移动", "中国联通", "中国电信", "话费", "宽带", "Apple", "iCloud", "会员"]),
        ("shopping", ["淘宝", "京东", "拼多多", "天猫", "唯品会", "优衣库", "迪卡侬", "宜家"]),
        ("entertainment", ["电影", "猫眼", "淘票票", "大麦", "乐园", "KTV", "健身"])
    ]

    static func normalizeMerchantKey(_ merchant: String) -> String {
        merchant
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: "（", with: "")
            .replacingOccurrences(of: "）", with: "")
    }

    /// Resolves account, ledger (family vs personal), and category using local rules only:
    /// 1) User's past merchant_rules memory
    /// 2) Account keyword matching (shared account -> automatically routes to family ledger)
    /// 3) Local category + family household heuristic
    static func resolve(_ bill: ParsedBill, now: Date = Date()) throws -> ResolvedBill {
        let db = DatabaseManager.shared
        let accounts = try db.fetchActiveAccounts()
        let merchantKey = normalizeMerchantKey(bill.merchant)
        let memoryRule = try db.fetchMerchantRule(for: merchantKey)

        // Step 1: Match payment method against configured account keywords
        let matchedAccount = matchAccount(paymentMethod: bill.paymentMethod, accounts: accounts)

        // Step 2: Determine target ledger (Family vs Personal)
        let ledgerId: String
        let reason: String
        if let acc = matchedAccount, acc.scope == .shared {
            ledgerId = DatabaseManager.familyLedgerID
            reason = "命中家庭共享账户「\(acc.name)」"
        } else if let rule = memoryRule {
            ledgerId = rule.defaultLedgerId
            reason = "命中历史商户偏好"
        } else if isLikelyFamilyExpense(merchant: bill.merchant) {
            ledgerId = DatabaseManager.familyLedgerID
            reason = "本地识别为家庭共同开支"
        } else {
            ledgerId = DatabaseManager.personalLedgerID
            reason = "默认归入个人账本"
        }

        // Step 3: Determine category
        let categoryId: String
        if bill.type == .transfer {
            categoryId = "transfer"
        } else if bill.type == .refund {
            categoryId = "refund"
        } else if bill.type == .income {
            categoryId = "salary"
        } else if let rule = memoryRule {
            categoryId = rule.categoryId
        } else {
            categoryId = classifyCategory(merchant: bill.merchant)
        }

        // Step 4: Payment label (privacy-safe when personal card pays a family bill)
        let paymentLabel: String
        if let acc = matchedAccount {
            paymentLabel = acc.name
        } else if !bill.paymentMethod.isEmpty {
            paymentLabel = bill.paymentMethod
        } else {
            paymentLabel = bill.channel.rawValue
        }

        let epoch = Int64(now.timeIntervalSince1970)
        let minuteBucket = epoch / 60
        let fingerprint = "\(minuteBucket)_\(bill.amountCents)_\(merchantKey)"

        let record = TransactionRecord(
            id: UUID().uuidString,
            ledgerId: ledgerId,
            accountId: matchedAccount?.id,
            targetAccountId: nil,
            type: bill.type,
            amountCents: bill.amountCents,
            categoryId: categoryId,
            merchant: bill.merchant,
            note: "",
            occurredAt: epoch,
            paidByMemberId: db.currentMemberId,
            paidByName: db.currentMemberName,
            paymentLabel: paymentLabel,
            fingerprint: fingerprint,
            isDeleted: false,
            movedOutOfFamilyAt: nil,
            updatedAt: epoch
        )

        return ResolvedBill(record: record, matchedAccount: matchedAccount, routingReason: reason)
    }

    private static func matchAccount(paymentMethod: String, accounts: [Account]) -> Account? {
        guard !paymentMethod.isEmpty else { return nil }
        let normalized = paymentMethod.lowercased()
        // Prefer shared accounts first if keywords overlap
        let ordered = accounts.sorted { ($0.scope == .shared ? 0 : 1) < ($1.scope == .shared ? 0 : 1) }
        for acc in ordered {
            for keyword in acc.matchKeywords where !keyword.isEmpty {
                if normalized.contains(keyword.lowercased()) {
                    return acc
                }
            }
        }
        return nil
    }

    private static func isLikelyFamilyExpense(merchant: String) -> Bool {
        familyHeuristicKeywords.contains { merchant.contains($0) }
    }

    private static func classifyCategory(merchant: String) -> String {
        for rule in categoryRules {
            if rule.keywords.contains(where: { merchant.contains($0) }) {
                return rule.categoryId
            }
        }
        return "other_expense"
    }
}
