import Foundation
import GRDB

enum LedgerKind: String, Codable, DatabaseValueConvertible {
    case personal
    case family
}

enum AccountScope: String, Codable, DatabaseValueConvertible {
    case shared
    case `private`
}

enum AccountType: String, Codable, DatabaseValueConvertible, CaseIterable {
    case debit
    case credit
    case wallet
    case sharedPot = "shared_pot"

    var displayName: String {
        switch self {
        case .debit: return "储蓄卡"
        case .credit: return "信用卡"
        case .wallet: return "电子钱包"
        case .sharedPot: return "家庭共同账户"
        }
    }
}

enum TransactionType: String, Codable, DatabaseValueConvertible, CaseIterable {
    case expense
    case income
    case transfer
    case refund

    var displayName: String {
        switch self {
        case .expense: return "支出"
        case .income: return "收入"
        case .transfer: return "转账"
        case .refund: return "退款"
        }
    }
}

enum ViewScope: String, CaseIterable, Identifiable {
    case family = "家庭"
    case personal = "我的"
    case all = "全部"

    var id: String { rawValue }
}

struct Ledger: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "ledgers"

    var id: String
    var name: String
    var kind: LedgerKind
    var ckZoneName: String?
    var monthlyBudgetCents: Int
    var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, name, kind
        case ckZoneName = "ck_zone_name"
        case monthlyBudgetCents = "monthly_budget_cents"
        case updatedAt = "updated_at"
    }
}

struct Account: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "accounts"

    var id: String
    var ledgerId: String
    var name: String
    var scope: AccountScope
    var type: AccountType
    var matchKeywordsJSON: String
    var initialBalanceCents: Int
    var anchorAt: Int64
    var isDeleted: Bool
    var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case ledgerId = "ledger_id"
        case name, scope, type
        case matchKeywordsJSON = "match_keywords"
        case initialBalanceCents = "initial_balance_cents"
        case anchorAt = "anchor_at"
        case isDeleted = "is_deleted"
        case updatedAt = "updated_at"
    }

    var matchKeywords: [String] {
        get {
            guard let data = matchKeywordsJSON.data(using: .utf8),
                  let list = try? JSONDecoder().decode([String].self, from: data) else {
                return []
            }
            return list
        }
        set {
            if let data = try? JSONEncoder().encode(newValue),
               let str = String(data: data, encoding: .utf8) {
                matchKeywordsJSON = str
            }
        }
    }
}

struct TransactionRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "transactions"

    var id: String
    var ledgerId: String
    var accountId: String?
    var targetAccountId: String?
    var type: TransactionType
    var amountCents: Int
    var categoryId: String
    var merchant: String
    var note: String
    var occurredAt: Int64
    var paidByMemberId: String
    var paidByName: String
    var paymentLabel: String
    var fingerprint: String
    var isDeleted: Bool
    var movedOutOfFamilyAt: Int64?
    var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case ledgerId = "ledger_id"
        case accountId = "account_id"
        case targetAccountId = "target_account_id"
        case type
        case amountCents = "amount_cents"
        case categoryId = "category_id"
        case merchant, note
        case occurredAt = "occurred_at"
        case paidByMemberId = "paid_by_member_id"
        case paidByName = "paid_by_name"
        case paymentLabel = "payment_label"
        case fingerprint
        case isDeleted = "is_deleted"
        case movedOutOfFamilyAt = "moved_out_of_family_at"
        case updatedAt = "updated_at"
    }

    var occurredDate: Date {
        Date(timeIntervalSince1970: TimeInterval(occurredAt))
    }

    var formattedAmount: String {
        MoneyFormat.yuan(fromCents: amountCents)
    }
}

struct MerchantRule: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "merchant_rules"

    var id: String { merchantKey }
    var merchantKey: String
    var categoryId: String
    var defaultLedgerId: String
    var hitCount: Int
    var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case merchantKey = "merchant_key"
        case categoryId = "category_id"
        case defaultLedgerId = "default_ledger_id"
        case hitCount = "hit_count"
        case updatedAt = "updated_at"
    }
}

struct AccountBalanceSummary: Identifiable, Hashable {
    var id: String { account.id }
    let account: Account
    let currentBalanceCents: Int
}

struct BillCategory: Identifiable, Hashable {
    let id: String
    let name: String
    let symbol: String
    let type: TransactionType

    static let all: [BillCategory] = [
        BillCategory(id: "dining", name: "餐饮", symbol: "fork.knife", type: .expense),
        BillCategory(id: "groceries", name: "买菜日用", symbol: "basket", type: .expense),
        BillCategory(id: "utilities", name: "水电物业", symbol: "bolt.fill", type: .expense),
        BillCategory(id: "transport", name: "交通出行", symbol: "car.fill", type: .expense),
        BillCategory(id: "shopping", name: "购物服饰", symbol: "bag.fill", type: .expense),
        BillCategory(id: "housing", name: "房贷房租", symbol: "house.fill", type: .expense),
        BillCategory(id: "medical", name: "医疗健康", symbol: "cross.case.fill", type: .expense),
        BillCategory(id: "entertainment", name: "休闲娱乐", symbol: "film.fill", type: .expense),
        BillCategory(id: "telecom", name: "通讯订阅", symbol: "wifi", type: .expense),
        BillCategory(id: "other_expense", name: "其他支出", symbol: "ellipsis.circle", type: .expense),
        BillCategory(id: "salary", name: "工资收入", symbol: "banknote.fill", type: .income),
        BillCategory(id: "bonus", name: "奖金理财", symbol: "chart.line.uptrend.xyaxis", type: .income),
        BillCategory(id: "transfer", name: "账户互转", symbol: "arrow.left.arrow.right", type: .transfer),
        BillCategory(id: "refund", name: "退款冲销", symbol: "arrow.uturn.backward.circle", type: .refund)
    ]

    static func find(_ id: String) -> BillCategory {
        all.first(where: { $0.id == id }) ?? all[9]
    }
}

enum MoneyFormat {
    static func yuan(fromCents cents: Int, signed: Bool = false) -> String {
        let absVal = Double(abs(cents)) / 100.0
        let formatted = String(format: "%.2f", absVal)
        if cents < 0 {
            return "-¥\(formatted)"
        }
        return signed && cents > 0 ? "+¥\(formatted)" : "¥\(formatted)"
    }
}

struct FamilySyncPacket: Codable {
    let senderMemberId: String
    let senderName: String
    let sharedAccounts: [Account]
    let familyTransactions: [TransactionRecord]
    let familyBudgetCents: Int
    var familyBudgetUpdatedAt: Int64? = nil
}

struct FullBackupArchive: Codable {
    let version: Int
    let exportedAt: Int64
    let memberName: String
    let ledgers: [Ledger]
    let accounts: [Account]
    let transactions: [TransactionRecord]
    let merchantRules: [MerchantRule]
    let remoteProvider: String
    let remoteEndpointURL: String
    let remoteApiKey: String
    let remoteFamilyCode: String
}
