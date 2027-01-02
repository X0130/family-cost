import Foundation

extension BillCategory {
    static let livingExpense = BillCategory(id:"living_expense",name:"生活支出",symbol:"house.fill",type:.expense)
    static let extraGroups: [BillCategory] = [
        livingExpense,
        .init(id:"car",name:"汽车养护",symbol:"fuelpump.fill",type:.expense),
        .init(id:"travel",name:"旅行度假",symbol:"airplane",type:.expense),
        .init(id:"education",name:"教育学习",symbol:"book.fill",type:.expense),
        .init(id:"kids",name:"育儿亲子",symbol:"figure.2.and.child.holdinghands",type:.expense),
        .init(id:"pets",name:"宠物",symbol:"pawprint.fill",type:.expense),
        .init(id:"social",name:"人情往来",symbol:"gift.fill",type:.expense),
        .init(id:"care",name:"美容护理",symbol:"scissors",type:.expense),
        .init(id:"sport",name:"运动健身",symbol:"dumbbell.fill",type:.expense),
        .init(id:"insurance",name:"保险保障",symbol:"shield.fill",type:.expense),
        .init(id:"sideline",name:"兼职副业",symbol:"briefcase.fill",type:.income),
        .init(id:"gifts",name:"礼金红包",symbol:"gift.fill",type:.income),
        .init(id:"reimburse",name:"报销",symbol:"doc.text.fill",type:.income),
        .init(id:"rent_income",name:"租金收入",symbol:"house.fill",type:.income)
    ]
    static let roots = original + extraGroups
    static let children: [BillCategory] = {
        // IDs are independent of titles so future copy changes don't break old bills.
        let groups: [String:String] = [
            "dining":"breakfast 早餐 sunrise.fill|lunch 午餐 sun.max.fill|dinner 晚餐 moon.fill|delivery 外卖 takeoutbag.and.cup.and.straw.fill|coffee 咖啡饮品 cup.and.saucer.fill|snacks 零食 birthday.cake.fill|party 聚餐 person.2.fill|night 夜宵 moon.stars.fill",
            "groceries":"market 买菜 carrot.fill|fruit 水果 leaf.fill|supermarket 超市 cart.fill|supplies 日用品 basket.fill",
            "transport":"metro 公交地铁 tram.fill|taxi 打车 car.fill|bike 共享单车 bicycle|train 火车高铁 train.side.front.car|flight 机票 airplane",
            "shopping":"clothes 衣服 tshirt.fill|shoes 鞋包 handbag.fill|digital 数码 laptopcomputer|appliance 家电 tv.fill|accessories 饰品 sparkles|online 网购 shippingbox.fill",
            "housing":"rent 房租 house.fill|mortgage 房贷 building.2.fill|decor 装修 paintbrush.fill|furniture 家具 sofa.fill|repair 维修 wrench.fill",
            "utilities":"water 水费 drop.fill|power 电费 bolt.fill|gas 燃气 flame.fill|estate 物业费 building.fill|clean 家政 sparkles",
            "telecom":"phone 话费 phone.fill|network 宽带 wifi|subscription 会员订阅 play.rectangle.fill|software 软件服务 app.fill",
            "medical":"doctor 看病 cross.case.fill|medicine 买药 pills.fill|checkup 体检 heart.text.square.fill|dentist 牙科 stethoscope",
            "entertainment":"movie 电影 film.fill|games 游戏 gamecontroller.fill|shows 演出 music.note|music 音乐 headphones",
            "car":"fuel 加油 fuelpump.fill|charge 充电 bolt.car.fill|parking 停车 parkingsign.circle.fill|toll 过路费 road.lanes|service 保养 wrench.fill|loan 车贷 car.fill",
            "travel":"hotel 住宿 bed.double.fill|ticket 景点门票 ticket.fill|tour 跟团游 map.fill",
            "education":"tuition 学费 graduationcap.fill|books 书籍 book.fill|course 课程 pencil",
            "kids":"milk 奶粉 waterbottle.fill|toys 玩具 puzzlepiece.fill|diaper 纸尿裤 bag.fill|nursery 托育 figure.child",
            "pets":"food 宠物食品 pawprint.fill|clinic 宠物医疗 cross.fill|groom 洗护 scissors",
            "social":"gift 礼物 gift.fill|redpacket 红包礼金 envelope.fill|parents 孝敬长辈 heart.fill|charity 捐赠 heart.circle.fill",
            "care":"hair 理发 scissors|skin 护肤美妆 sparkles|spa 按摩 hand.raised.fill",
            "sport":"gym 健身房 dumbbell.fill|gear 运动装备 figure.run|court 场地费 sportscourt.fill",
            "insurance":"life 人身保险 heart.fill|vehicle 车险 car.fill|health 医疗险 cross.case.fill",
            "other_expense":"post 快递费 shippingbox.fill|tax 税费 doc.text.fill",
            "salary":"base 基本工资 banknote.fill|extra 加班费 clock.fill|benefit 津贴补助 wallet.bifold.fill",
            "bonus":"reward 奖金 medal.fill|interest 利息 percent|dividend 分红 chart.bar.fill|fund 投资收益 chart.line.uptrend.xyaxis",
            "sideline":"freelance 兼职收入 briefcase.fill|sales 经营收入 storefront.fill|resale 闲置转卖 shippingbox.fill",
            "gifts":"lucky 红包收入 envelope.fill|present 礼金收入 gift.fill",
            "other_income":"cashback 返现 arrow.uturn.backward.circle|prize 中奖 star.fill"
        ]
        var result = [BillCategory]()
        for root in roots {
            for entry in (groups[root.id] ?? "").split(separator:"|") {
                let fields = entry.split(separator:" ").map(String.init)
                guard fields.count == 3 else { continue }
                result.append(.init(id:root.id + "." + fields[0], name:fields[1], symbol:fields[2], type:root.type, parentID:root.id))
            }
        }
        return result
    }()
    static let builtins = Dictionary(uniqueKeysWithValues: (roots + children).map { ($0.id,$0) })
    static var all: [BillCategory] { roots + children + CategoryCatalog.custom }
    var groupID: String { parentID ?? id }
    static func common(for type: TransactionType, recent: [TransactionRecord] = []) -> [BillCategory] {
        let kind: TransactionType = type == .refund ? .expense : type
        let defaults = kind == .income
            ? ["salary","bonus.reward","sideline","gifts","reimburse","bonus.interest","rent_income","other_income"]
            : ["dining","groceries","transport","shopping","dining.delivery","dining.coffee","housing","medical"]
        let counts = Dictionary(grouping: recent.filter { $0.type == kind }, by: \.categoryId)
        let popular = counts.keys.sorted { a,b in
            let l = counts[a]?.count ?? 0, r = counts[b]?.count ?? 0
            return l == r ? a < b : l > r
        }
        var seen = Set<String>()
        return Array((popular + defaults).compactMap { key -> BillCategory? in
            let entry = find(key)
            guard entry.id == key, entry.type == kind, seen.insert(key).inserted else { return nil }
            return entry
        }.prefix(8))
    }
    // Never send a custom name or ID to the analysis endpoint.
    static func reviewGroups(_ shares: [String:Int]) -> [String:Int] {
        let safe = Set(["dining","groceries","utilities","transport","shopping","housing","medical","entertainment","telecom","bank_fee","other_expense"])
        return shares.reduce(into: [String:Int]()) { output, entry in
            let parent = find(entry.key).groupID
            let key = safe.contains(parent) ? parent : (parent == "car" ? "transport" : "other_expense")
            output[key,default:0] += entry.value
        }
    }
}

enum CategoryCatalog {
    static let key = "fc_category_catalog_v14"
    static let symbols = ["tag.fill","heart.fill","fork.knife","cup.and.saucer.fill","cart.fill","gift.fill","bag.fill","house.fill","car.fill","airplane","pawprint.fill","book.fill","gamecontroller.fill","cross.case.fill","scissors","dumbbell.fill","banknote.fill","star.fill","briefcase.fill","person.2.fill"]
    static var ids: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static var custom: [BillCategory] { ids.compactMap(decode) }
    static func normalized(_ name: String) -> String {
        name.filter { !$0.isWhitespace }.folding(options: [.caseInsensitive,.widthInsensitive], locale: Locale(identifier:"zh_CN"))
    }
    // A shared bill carries only its selected category, not the device's private catalog.
    static func decode(_ id: String) -> BillCategory? {
        guard id.hasPrefix("fc1."), id.utf8.count <= 200 else { return nil }
        let parts = id.components(separatedBy: ".")
        guard parts.count == 4, let root = BillCategory.roots.first(where: { $0.id == parts[1] }),
              root.type == .expense || root.type == .income,
              let i = Int(parts[2]), symbols.indices.contains(i),
              let data = Data(base64Encoded: parts[3]), let name = String(data: data, encoding:.utf8),
              valid(name) else { return nil }
        return BillCategory(id:id, name:name, symbol:symbols[i], type:root.type, parentID:root.id)
    }
    static func valid(_ name: String) -> Bool {
        !normalized(name).isEmpty && name.count <= 16 && name.utf8.count <= 96 &&
        name.rangeOfCharacter(from: .controlCharacters) == nil
    }
    static func add(_ input: String, parent: String, symbol: Int) throws -> BillCategory {
        let name = input.trimmingCharacters(in:.whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard valid(name) else { throw LedgerError("请输入 1 至 16 个字符的分类名") }
        let id = "fc1.\(parent).\(symbol)." + Data(name.utf8).base64EncodedString()
        guard let item = decode(id) else { throw LedgerError("请重新选择分组和图标") }
        guard !BillCategory.all.contains(where: { $0.type == item.type && normalized($0.name) == normalized(name) }) else {
            throw LedgerError("同一收支类型已有这个名称，请换一个名称")
        }
        include([id])
        return item
    }
    private static let lock = NSLock()
    static func include(_ keys: [String]) {
        guard keys.contains(where: { $0.hasPrefix("fc1.") }) else { return }
        lock.lock()
        defer { lock.unlock() }
        var list = ids
        var known = Set(list)
        for id in keys where id.hasPrefix("fc1.") && !known.contains(id) {
            if decode(id) != nil { list.append(id); known.insert(id) }
        }
        if list.count != ids.count { UserDefaults.standard.set(list, forKey: key) }
    }
}
