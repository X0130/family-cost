import Foundation
import NaturalLanguage

struct ResolvedBill {
    let record: TransactionRecord
    let matchedAccount: Account?
    let routingReason: String
}

enum BillResolver {
    private static let familyHeuristicKeywords = [
        "山姆", "盒马", "叮咚", "美团买菜", "朴朴", "永辉", "大润发", "物美", "超市", "菜市场", "果蔬", "生鲜",
        "国家电网", "电费", "水费", "燃气", "物业", "宽带", "房贷", "房租", "宜家", "母婴", "药房", "医院", "猫粮", "狗粮"
    ]

    /// Weighted lexicon used together with NaturalLanguage Chinese word tokenization
    private static let weightedCategoryLexicon: [(categoryId: String, strong: [String], soft: [String])] = [
        ("groceries",
         ["山姆", "盒马", "叮咚", "朴朴", "买菜", "永辉", "大润发", "超市", "菜市场", "生鲜", "果蔬"],
         ["水果", "蔬菜", "牛奶", "鸡蛋", "排骨", "猪肉", "牛肉", "日用", "纸巾", "便利店", "粮油", "母婴", "猫粮"]),
        ("dining",
         ["瑞幸", "星巴克", "霸王茶姬", "喜茶", "麦当劳", "肯德基", "美团外卖", "饿了么", "外卖", "火锅", "烧烤", "面馆", "咖啡", "奶茶"],
         ["餐", "饭", "汉堡", "鸡腿", "披萨", "寿司", "包子", "早餐", "午餐", "晚餐", "食堂", "小吃", "粉", "粥", "茶", "甜品", "烘焙"]),
        ("utilities",
         ["国家电网", "电费", "水费", "燃气", "物业", "暖气", "供暖"],
         ["能源", "自来水", "电网", "煤气", "物业费"]),
        ("transport",
         ["滴滴", "打车", "高德打车", "地铁", "公交", "铁路", "12306", "中石化", "中石油", "加油", "充电桩", "停车", "ETC"],
         ["出行", "打车", "高速", "航空", "机票", "火车", "车费", "洗车", "保养"]),
        ("housing",
         ["房贷", "房租", "链家", "自如", "贝壳", "公积金"],
         ["租金", "按揭", "租房", "装修", "家具"]),
        ("medical",
         ["医院", "诊所", "药房", "大药房", "体检", "牙科", "口腔"],
         ["门诊", "挂号", "药", "疫苗", "医疗", "保健", "眼科"]),
        ("telecom",
         ["中国移动", "中国联通", "中国电信", "话费", "宽带", "Apple", "iCloud", "会员"],
         ["流量", "订阅", "网费", "月卡", "年卡", "VIP"]),
        ("shopping",
         ["淘宝", "京东", "拼多多", "天猫", "唯品会", "优衣库", "迪卡侬", "宜家", "无印良品"],
         ["旗舰店", "服饰", "鞋", "衣", "百货", "数码", "家电", "家居", "护肤"]),
        ("entertainment",
         ["电影", "猫眼", "淘票票", "大麦", "乐园", "KTV", "健身"],
         ["门票", "演出", "游戏", "球馆", "游泳", "旅游", "酒店", "民宿"])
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

    /// Resolves account, ledger (family vs personal), and category using local rules + NaturalLanguage NLP:
    /// 1) Account keyword matching (shared account -> automatically routes to family ledger)
    /// 2) User's past merchant_rules memory
    /// 3) Local NLP weighted category + household heuristic
    static func resolve(_ bill: ParsedBill, now: Date = Date(), screenshot: Bool = false, automatic:Bool = false) throws -> ResolvedBill {
        let db = DatabaseManager.shared
        let accounts = try db.fetchActiveAccounts()
        let merchantKey = normalizeMerchantKey(bill.merchant)
        let memoryRule = try db.fetchMerchantRule(for: merchantKey)
        let semanticText = "\(bill.merchant) \(bill.suggestedNote)"

        let archived = WalletPrefs.archived
        let personalOnly = (screenshot || automatic) && UserDefaults.standard.bool(forKey:"fc15_localOnly")
        let familyCapture = screenshot && !personalOnly
        let visible = accounts.filter { !archived.contains($0.id) }
        let eligible = visible.filter { account in
            if personalOnly { return account.scope == .private && account.ledgerId == DatabaseManager.personalLedgerID }
            if !screenshot { return true }
            return familyCapture
                ? account.scope == .shared && account.ledgerId == DatabaseManager.familyLedgerID
                : account.scope == .private && account.ledgerId == DatabaseManager.personalLedgerID
        }
        var matchedAccount:Account?
        if screenshot {
            matchedAccount = screenshotAccount(type:bill.type,method:bill.paymentMethod,family:familyCapture,
                                               member:!bill.payerLabel.isEmpty,accounts:eligible)
        } else {
            matchedAccount = matchAccount(paymentMethod:bill.paymentMethod,accounts:eligible)
        }
        if !screenshot, matchedAccount == nil, !bill.paymentMethod.contains(Account.pocketKeyword), let tail = extractFourDigitTail(in: bill.paymentMethod) {
            matchedAccount = autoCreatePrivateCardAccount(
                paymentMethod: bill.paymentMethod,
                tail: tail,
                existingAccounts: accounts,
                db: db
            )
        }

        let ledgerId: String
        let reason: String
        if personalOnly {
            ledgerId = DatabaseManager.personalLedgerID
            reason = "家庭自动记账已关闭"
        } else if screenshot {
            ledgerId = DatabaseManager.familyLedgerID
            reason = "截屏记入家庭账本"
        } else if let rule = memoryRule {
            ledgerId = rule.defaultLedgerId
            reason = "命中历史商户偏好"
        } else if let acc = matchedAccount, acc.scope == .shared {
            ledgerId = DatabaseManager.familyLedgerID
            reason = "命中家庭共享账户「\(acc.name)」"
        } else if isLikelyFamilyExpense(text: semanticText) {
            ledgerId = DatabaseManager.familyLedgerID
            reason = "本地语义识别为家庭共同开支"
        } else {
            ledgerId = DatabaseManager.personalLedgerID
            reason = "默认归入个人账本"
        }

        let categoryId: String
        if bill.type == .transfer {
            categoryId = "transfer"
        } else if bill.type == .refund {
            categoryId = "refund"
        } else if bill.type == .income {
            categoryId = semanticText.contains("工资") ? "salary" : "other_income"
        } else if let rule = memoryRule, !screenshot || rule.categoryId != "other_expense" {
            categoryId = BillCategory.find(rule.categoryId).type == .expense ? rule.categoryId : "other_expense"
        } else {
            categoryId = classifyCategoryNLP(merchant: bill.merchant, note: bill.suggestedNote)
        }

        let paymentLabel: String
        if let acc = matchedAccount {
            paymentLabel = acc.name
        } else if screenshot {
            paymentLabel = "未关联账户"
        } else if !bill.paymentMethod.isEmpty {
            paymentLabel = bill.paymentMethod
        } else {
            paymentLabel = bill.channel.rawValue
        }

        var payerID = db.currentMemberId
        var payerName = db.currentMemberName
        if !bill.payerLabel.isEmpty {
            guard familyCapture else { throw LedgerError("成员支出只能记入家庭账本") }
            let members = try db.receiptMembers()
            guard let id = db.receiptPayer(bill.payerLabel,members:members), let name = members[id] else {
                throw LedgerError("未匹配到唯一家庭成员，请在家庭账本的截图识别中选一次付款人")
            }
            payerID = id
            payerName = name
        }
        let epoch = Int64((bill.created ?? now).timeIntervalSince1970)
        let minuteBucket = epoch / 60
        let fingerprint:String
        if !bill.orderKey.isEmpty { fingerprint = bill.orderKey }
        else if let event = bill.externalEventId { fingerprint = event }
        else if screenshot { fingerprint = "capture:" + UUID().uuidString }
        else if bill.channel == .applePay { fingerprint = "wallet:" + UUID().uuidString }
        else { fingerprint = "\(minuteBucket)_\(bill.amountCents)_\(merchantKey)" }

        var record = TransactionRecord(
            id: UUID().uuidString,
            ledgerId: ledgerId,
            accountId: matchedAccount?.id,
            targetAccountId: nil,
            type: bill.type,
            amountCents: bill.amountCents,
            categoryId: categoryId,
            merchant: bill.merchant,
            note: bill.suggestedNote,
            occurredAt: epoch,
            paidByMemberId: payerID,
            paidByName: payerName,
            paymentLabel: paymentLabel,
            fingerprint: fingerprint,
            isDeleted: false,
            movedOutOfFamilyAt: nil,
            eventTag: "",
            partnerAckBy: "",
            partnerComment: "",
            needsReview: (bill.type == .transfer),
            updatedAt: Int64(Date().timeIntervalSince1970)
        )

        if (automatic || screenshot) && bill.type != .transfer {
            // A remembered daily account replaces the name lookup, never an explicit bank card.
            let fallback = !screenshot && matchedAccount == nil && extractFourDigitTail(in:bill.paymentMethod) == nil && !bill.paymentMethod.contains(Account.pocketKeyword)
            if fallback, let saved = UserDefaults.standard.string(forKey:record.accountPreference),
               let account = eligible.first(where:{ $0.id == saved && $0.ledgerId == ledgerId && !$0.isDeleted }) {
                matchedAccount = account
                record.accountId = account.id
                record.paymentLabel = account.name
            }
            if matchedAccount == nil {
                record.paymentLabel = "未关联账户"
                record.needsReview = true
                record.unresolvedTransfer = true
            }
        }
        return ResolvedBill(record: record, matchedAccount: matchedAccount, routingReason: reason)
    }

    // Shared by the review sheet and the background shortcut. Never borrow
    // a private or archived account, even if an old preference still points to it.
    static func screenshotAccount(type:TransactionType,method:String,family:Bool,member:Bool,
                                  accounts:[Account],defaults:UserDefaults = .standard) -> Account? {
        guard type != .transfer else { return nil }
        let ledger = family ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID
        let archived = WalletPrefs.archived
        let active = accounts.filter {
            !$0.isDeleted && !archived.contains($0.id) && $0.ledgerId == ledger && ($0.scope == .shared) == family
        }
        let key = TransactionRecord.accountPreference(ledger:ledger,source:"capture",type:type)
        let preferred = defaults.string(forKey:key).flatMap { id in active.first { $0.id == id } }
        let pocket = method.contains(Account.pocketKeyword)
        if family && (type == .expense || type == .refund) && (!pocket || member) {
            return preferred ?? dailyAccount(in:active)
        }
        if pocket { return matchAccount(paymentMethod:method,accounts:active) }
        let exact = active.filter { !method.isEmpty && $0.name == method }
        if !exact.isEmpty { return exact.count == 1 ? exact.first : nil }
        if let found = matchAccount(paymentMethod:method,accounts:active) { return found }
        return extractFourDigitTail(in:method) == nil ? preferred : nil
    }

    static func dailyAccount(in accounts:[Account]) -> Account? {
        let family = accounts.filter { !$0.isDeleted && $0.scope == .shared && $0.ledgerId == DatabaseManager.familyLedgerID }
        guard let i = ScreenshotPolicy.dailyIndex(family.map(\.name)) else { return nil }
        return family[i]
    }

    /// Automatically registers a newly encountered 4-digit bank card tail as a private account
    /// so the user never has to pre-create cards manually before SMS/screenshot auto-accounting works.
    private static func autoCreatePrivateCardAccount(
        paymentMethod: String,
        tail: String,
        existingAccounts: [Account],
        db: DatabaseManager
    ) -> Account? {
        let hasAnyOwner = existingAccounts.contains {
            $0.name.contains(tail) || $0.matchKeywords.contains(where: { $0.contains(tail) })
        }
        guard !hasAnyOwner else { return nil }

        let now = Int64(Date().timeIntervalSince1970)
        let cardType: AccountType = paymentMethod.contains("信用卡") ? .credit : .debit
        let cleanName = paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = cleanName.contains(tail) ? cleanName : "银行卡(\(tail))"
        let newAcc = Account(
            id: "acc_auto_\(tail)",
            ledgerId: DatabaseManager.personalLedgerID,
            name: displayName,
            scope: .private,
            type: cardType,
            matchKeywordsJSON: "[\"\(tail)\"]",
            initialBalanceCents: 0,
            anchorAt: now,
            isDeleted: false,
            updatedAt: now
        )
        do {
            try db.saveAccount(newAcc)
            return newAcc
        } catch {
            return nil
        }
    }

    private static func extractFourDigitTail(in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?<!\d)(\d{4})(?!\d)"#),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }

    static func matchAccount(paymentMethod: String, accounts: [Account]) -> Account? {
        guard !paymentMethod.isEmpty else { return nil }
        let normalized = paymentMethod.lowercased()
        if normalized.contains(Account.pocketKeyword) {
            let pockets = accounts.filter(\.isAlipayPocket)
            // Do not route an ambiguous payment into another ledger or a generic Alipay wallet.
            if pockets.count == 1 { return pockets.first }
            let named = pockets.filter { $0.name != Account.pocketName && !$0.name.isEmpty && normalized.contains($0.name.lowercased()) }
            return named.count == 1 ? named.first : nil
        }
        let ordered = accounts.sorted { ($0.scope == .shared ? 0 : 1) < ($1.scope == .shared ? 0 : 1) }

        if let targetTail = extractFourDigitTail(in: paymentMethod) {
            let exactMatches = ordered.filter { acc in
                acc.matchKeywords.contains(where: { $0.contains(targetTail) }) || acc.name.contains(targetTail)
            }
            if exactMatches.count == 1 {
                return exactMatches.first
            }
            if exactMatches.count > 1 {
                let bankMatches = exactMatches.filter { acc in
                    acc.matchKeywords.contains { kw in !kw.allSatisfy(\.isNumber) && normalized.contains(kw.lowercased()) }
                }
                return bankMatches.count == 1 ? bankMatches.first : nil
            }
            // Never fall back to another card account (e.g. starter 8821) when a real 4-digit tail is present!
            return nil
        }

        var best: (account: Account, kwLen: Int)?
        for acc in ordered {
            if acc.isAlipayPocket && normalized.contains("支付宝") { continue }
            for keyword in acc.matchKeywords where !keyword.isEmpty {
                if normalized.contains(keyword.lowercased()) {
                    if best == nil || keyword.count > best!.kwLen {
                        best = (acc, keyword.count)
                    }
                }
            }
        }
        return best?.account
    }

    private static func isLikelyFamilyExpense(text: String) -> Bool {
        familyHeuristicKeywords.contains { text.contains($0) }
    }

    /// Uses Apple's on-device NaturalLanguage Chinese word tokenizer + weighted scoring.
    /// Zero extra binary size and safe inside background AppIntent memory limits.
    static func classifyCategoryNLP(merchant: String, note: String) -> String {
        let combined = "\(merchant) \(note)"
        if note == "充电" || ScreenshotPolicy.isCharge(combined) { return "transport" }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = combined
        tokenizer.setLanguage(.simplifiedChinese)

        var tokens: Set<String> = []
        tokenizer.enumerateTokens(in: combined.startIndex..<combined.endIndex) { range, _ in
            let token = String(combined[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty { tokens.insert(token) }
            return true
        }

        var bestCategory = "other_expense"
        var bestScore = 0

        for entry in weightedCategoryLexicon {
            var score = 0
            for kw in entry.strong {
                if merchant.contains(kw) { score += 5 }
                else if note.contains(kw) { score += 3 }
                if tokens.contains(kw) { score += 2 }
            }
            for kw in entry.soft {
                if merchant.contains(kw) { score += 2 }
                else if note.contains(kw) { score += 2 }
                if tokens.contains(kw) { score += 2 }
            }
            if score > bestScore {
                bestScore = score
                bestCategory = entry.categoryId
            }
        }
        return bestCategory
    }
}
