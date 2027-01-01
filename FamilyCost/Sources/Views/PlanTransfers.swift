import SwiftUI

struct PlanMonthSummary: View {
    let items:[RecurringItem]
    let payments:[String:PlanPaymentState]
    let hidden:Bool

    var body:some View {
        let expenses = items.filter { !$0.isTransfer }
        let transfers = items.filter(\.isTransfer)
        let booked = items.filter { payments[$0.id]?.booked == true }.count
        let ready = items.allSatisfy { payments[$0.id] != nil }
        VStack(alignment:.leading,spacing:10) {
            if expenses.isEmpty || transfers.isEmpty {
                metric(expenses.isEmpty ? "本月转账" : "本月支出",items,compact:false)
            } else {
                ViewThatFits(in:.horizontal) {
                    HStack(spacing:22) {
                        metric("本月支出",expenses,compact:true).fixedSize(horizontal:true,vertical:false)
                        Spacer(minLength:0)
                        metric("本月转账",transfers,compact:true).fixedSize(horizontal:true,vertical:false)
                    }
                    VStack(alignment:.leading,spacing:12) {
                        metric("本月支出",expenses,compact:true)
                        metric("本月转账",transfers,compact:true)
                    }
                }
            }
            Text(ready ? "共 \(items.count) 笔 · 已入账 \(booked) 笔" : "共 \(items.count) 笔")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical,6)
        .listRowBackground(LedgerPalette.summary)
    }

    private func metric(_ title:String,_ plans:[RecurringItem],compact:Bool) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(MoneyFormat.display(plans.reduce(0) { $0 + $1.amountCents },hidden:hidden))
                .font((compact ? Font.title2 : Font.largeTitle).bold().monospacedDigit())
                .foregroundStyle(LedgerPalette.pine)
                .lineLimit(1).minimumScaleFactor(0.55)
        }.accessibilityElement(children:.combine)
    }
}

struct PlanTransferFields:View {
    let personal:Bool
    @Binding var source:String
    @Binding var target:String
    @EnvironmentObject private var model:AppViewModel
    @State private var adding = false

    private var accounts:[Account] { model.planAccounts(personal:personal) }
    static func valid(_ accounts:[Account],from:String,to:String) -> Bool {
        !from.isEmpty && !to.isEmpty && from != to &&
            accounts.contains { $0.id == from } && accounts.contains { $0.id == to }
    }

    var body:some View {
        Section {
            picker("转出账户",selection:$source,excluding:target)
            picker("转入账户",selection:$target,excluding:source)
            if accounts.count < 2 {
                Button { adding = true } label: {
                    Label(personal ? "新建个人账户" : "新建家庭账户",systemImage:"plus.circle")
                }
                .sheet(isPresented:$adding) {
                    AddAccountSheet(scope:personal ? .private : .shared,pocket:false)
                }
            } else if Self.valid(accounts,from:source,to:target) {
                Button {
                    let previous = source
                    source = target
                    target = previous
                } label: {
                    Label("交换转账方向",systemImage:"arrow.up.arrow.down")
                }
            }
        } footer: {
            if accounts.count < 2 {
                Text("同一账本中至少需要两个可用账户。")
            } else {
                Text("转账只调整两边的账面余额，不计收支，也不会发起银行转账。")
            }
        }
    }

    private func picker(_ title:String,selection:Binding<String>,excluding:String) -> some View {
        Picker(title,selection:selection) {
            Text("请选择").tag("")
            if !selection.wrappedValue.isEmpty && !accounts.contains(where:{ $0.id == selection.wrappedValue }) {
                Text("已停用，请重选").tag(selection.wrappedValue).disabled(true)
            }
            ForEach(accounts) { account in
                Text(account.name).tag(account.id).disabled(account.id == excluding)
            }
        }
    }
}

#if targetEnvironment(simulator) && FAMILY_TESTFLIGHT
extension AppViewModel {
    // Called only by the disposable installation check with its own fixture accounts.
    private func verifyGoalTracking() throws {
        addSavingsGoal(name:"测试个人目标",targetCents:200000,initialCents:100000,
                       deadlineText:"",personal:true,followsNetAssets:true)
        guard let personal = personalGoals.first, personal.followsNetAssets else { preconditionFailure() }
        setGoalTracking(personal,enabled:false)
        precondition(personalGoals.first?.progress(netAssets:0).saved == 100000)
        deleteSavingsGoal(personal)

        let fixture = accountSummaries.filter { $0.id.hasPrefix("ci-shared") || $0.id.hasPrefix("ci-private") }
        let gold = Holding(kind:.gold,units:"1")
        let holding = Holding(kind:.other,name:"测试理财",units:"2",basis:"10",manual:"10")
        let shared = try SavingsGoal.positionRow(holding,removed:false,revision:1)
        let missing = try SavingsGoal.positionRow(gold,removed:false,revision:1)
        let local = try JSONEncoder().encode([holding])
        func totals(_ scope:ViewScope) -> LedgerNetAssets {
            LedgerNetAssets(scope:scope,accounts:fixture,privateData:local,goals:[shared,missing],book:PriceBook())
        }
        let family = totals(.family)
        precondition(family.net == 152000 && family.incomplete)
        precondition(totals(.personal).net == 189500 && !totals(.personal).incomplete)
        precondition(totals(.all).net == family.net + totals(.personal).net)

        let store = try DatabaseManager(testFile:FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".sqlite"))
        var goal = SavingsGoal(id:"goal_ci",name:"测试目标",targetCents:200000,currentCents:0,
                               deadlineText:"",isDeleted:false,updatedAt:1)
        try goal.addDeposit(2500,member:"test",name:"成员")
        let legacy = try JSONDecoder().decode(SavingsGoal.self,from:JSONEncoder().encode(goal))
        precondition(!legacy.followsNetAssets && legacy.progress(netAssets:family.net).saved == 2500)
        try store.saveSavingsGoal(goal)
        try store.setGoalTracking(id:goal.id,enabled:true)
        do {
            try store.contributeToSavingsGoal(id:goal.id,deltaCents:100)
            preconditionFailure("Manual deposit accepted on linked goal")
        } catch is LedgerError {}
        let packet = try store.makeSanitizedFamilySyncPacket()
        let wire = try JSONDecoder().decode(FamilySyncPacket.self,from:JSONEncoder().encode(packet))
        guard let linked = wire.savingsGoals?.first(where:{ $0.id == goal.id }) else {
            preconditionFailure("Missing savings goal")
        }
        let actual = linked.progress(netAssets:family.net)
        precondition(linked.followsNetAssets && linked.currentCents == 2500 && actual.saved == family.net)
        precondition(actual.remaining == 48000 && actual.fraction == 0.76)
        precondition(linked.progress(netAssets:-500).fraction == 0 && linked.progress(netAssets:-500).remaining == 200500)
        precondition(linked.progress(netAssets:250000).fraction == 1 && linked.progress(netAssets:250000).remaining == 0)
        try store.setGoalTracking(id:goal.id,enabled:false)
        _ = try store.applyFamilySyncPacket(wire)
        let manual = try store.fetchSavingsGoals().first
        precondition(manual?.followsNetAssets == false && manual?.progress(netAssets:family.net).saved == 2500)
        precondition(manual?.depositsJSON == goal.depositsJSON)
        try store.contributeToSavingsGoal(id:goal.id,deltaCents:100)
        let saved = try store.fetchSavingsGoals().first
        precondition(saved?.currentCents == 2600 && saved?.deposits.count == 2)
        let second = SavingsGoal(id:"goal_ci_other",name:"另一目标",targetCents:30000,currentCents:500,
                                 deadlineText:"",isDeleted:false,updatedAt:1)
        try store.saveSavingsGoal(second)
        try store.setGoalTracking(id:second.id,enabled:true)
        let goals = try store.fetchSavingsGoals()
        precondition(goals.first { $0.id == goal.id } == saved)
        precondition(goals.first { $0.id == second.id }?.followsNetAssets == true)

        // A newer deposit made with a stale manual setting does not switch modes.
        var baseline = legacy
        try baseline.setTracking(true,now:2)
        try baseline.setTracking(false,now:3)
        var auto = baseline, offline = baseline
        try auto.setTracking(true,now:4)
        try offline.addDeposit(600,member:"peer",name:"家人")
        offline.updatedAt = 5
        for var merged in [try auto.merging(offline),try offline.merging(auto)] {
            precondition(merged.followsNetAssets && merged.progress(netAssets:family.net).saved == family.net)
            try merged.setTracking(false,now:7)
            precondition(merged.progress(netAssets:family.net).saved == 3100 && merged.deposits.count == 2)
        }
    }

    func verifyTransferPlansOnSimulator() {
        let today = Date()
        let c = Calendar.current
        let fixedCost = monthlyFixedCostCents
        scope = .all
        for personal in [true,false] {
            let from = personal ? "ci-private" : "ci-shared"
            let to = from + "-target"
            let amount = personal ? 2500 : 10000
            if !recurringItems.contains(where:{ $0.isTransfer && $0.personal == personal }) {
                let created = addRecurringItem(name:"CI recurring transfer",cents:amount,cycle:.monthly,
                    billingDay:c.component(.day,from:today),billingMonth:c.component(.month,from:today),
                    categoryId:"transfer",personal:personal,first:today,installments:2,accountID:from,
                    automatic:!personal,transferTo:to)
                precondition(created)
                if personal, let manual = recurringItems.first(where:{ $0.isTransfer && $0.personal }) {
                    let recorded = recordRecurringItemNow(manual)
                    precondition(recorded)
                    configurePlan(manual,accountID:from,automatic:true)
                }
            }
        }
        scope = .personal
        runScheduledBills()
        runScheduledBills()
        precondition(monthlyFixedCostCents == fixedCost)
        let expected = ["ci-private":85000,"ci-private-target":102500,"ci-shared":40000,"ci-shared-target":110000]
        for (id,value) in expected {
            precondition(accountSummaries.first { $0.id == id }?.currentBalanceCents == value)
        }
        do {
            try verifyGoalTracking()
            let db = DatabaseManager.shared
            let packet = try db.makeSanitizedFamilySyncPacket()
            let data = try JSONEncoder().encode(packet)
            let decoded = try JSONDecoder().decode(FamilySyncPacket.self,from:data)
            let moves = (decoded.recurringItems ?? []).filter(\.isTransfer)
            let transactions = decoded.familyTransactions.filter { $0.type == .transfer }
            precondition(moves.count == 1 && moves[0].isDeleted)
            precondition(moves[0].fromFamilySync?.transferFromID == "ci-shared")
            precondition(moves[0].fromFamilySync?.transferToID == "ci-shared-target")
            precondition(moves[0].fromFamilySync?.isDeleted == false)
            precondition(transactions.count == 1 && transactions[0].netCost == 0)
            precondition(transactions[0].accountId == "ci-shared" && transactions[0].targetAccountId == "ci-shared-target")
            // Simulate an older app re-encoding only fields it knows.
            var echo = moves[0]
            echo.transferFromID = nil
            echo.transferToID = nil
            echo.firstMonth = nil
            echo.installmentCount = nil
            let oldData = try JSONEncoder().encode(echo)
            let legacy = try JSONDecoder().decode(RecurringItem.self,from:oldData)
            precondition(legacy.isDeleted)
            guard let restored = legacy.fromFamilySync else { preconditionFailure("Lost transfer on sync") }
            precondition(restored.transferFromID == "ci-shared" && restored.transferToID == "ci-shared-target")
            precondition(!restored.isDeleted && restored.firstMonth == ScheduleMath.monthIndex(today))
            precondition(restored.installmentCount == 2 && restored.categoryId == "transfer")
            echo.transferToID = "other"
            precondition(echo.fromFamilySync == nil)
            echo.categoryId = "fc.transfer.v1.broken"
            precondition(echo.fromFamilySync == nil)
            let automaticBill = try db.planBill(restored,month:today)
            precondition(automaticBill?.id == transactions[0].id)
            // Link the same real fixture from a different period key without creating a bill.
            var other = restored
            other.id = "rec_linked_check"
            try db.matchPlan(other,month:today,billID:transactions[0].id)
            let linked = try db.planBill(other,month:today)
            precondition(linked?.id == transactions[0].id)
            _ = try db.softDeleteTransaction(id:transactions[0].id)
            let gone = try db.paymentStates([other,restored],in:today)
            precondition(gone[other.id] == .outdated && gone[restored.id] == .removed)
            let deleted = try db.planBill(other,month:today)
            precondition(deleted == nil)
            _ = try db.restoreTransaction(id:transactions[0].id)
            try db.matchPlan(other,month:today,billID:nil)
            var bad = restored
            bad.transferToID = bad.transferFromID
            precondition(planPair(bad) == nil)
            bad.transferToID = "ci-private"
            precondition(planPair(bad) == nil)
            bad.transferToID = "ci-deleted"
            precondition(planPair(bad) == nil)
            bad.isDeleted = true
            let tombstone = bad.forFamilySync(shared:[])
            precondition(tombstone?.fromFamilySync?.isDeleted == true)
            let marker = FileManager.default.temporaryDirectory.appendingPathComponent("fc-goal-check")
            try Data("completed".utf8).write(to:marker,options:.atomic)
        } catch { preconditionFailure("Recurring transfer verification failed") }
    }
}
#endif

struct PlanRoute:View {
    let item:RecurringItem
    @EnvironmentObject private var model:AppViewModel

    var body:some View {
        if let pair = model.planPair(item) {
            Text(pair.from.name + " → " + pair.to.name)
                .accessibilityLabel("从\(pair.from.name)转入\(pair.to.name)")
        } else {
            Text("账户不可用 · 已暂停").foregroundStyle(LedgerPalette.apricot)
        }
    }
}

struct PlanTransferRepair:View {
    let item:RecurringItem
    @EnvironmentObject private var model:AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var source:String
    @State private var target:String

    init(item:RecurringItem) {
        self.item = item
        _source = State(initialValue:item.transferFromID ?? "")
        _target = State(initialValue:item.transferToID ?? "")
    }

    var body:some View {
        NavigationStack {
            Form {
                PlanTransferFields(personal:item.personal,source:$source,target:$target)
                Section {
                    Text("只更改未入账的期次。之前暂停的转账请核对后手动补记。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("重选转账账户")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") {
                        if model.repairTransfer(item,from:source,to:target) { dismiss() }
                    }.disabled(!PlanTransferFields.valid(model.planAccounts(personal:item.personal),from:source,to:target))
                }
            }
            .ledgerAlert(model)
        }
    }
}
