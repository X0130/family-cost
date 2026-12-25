import SwiftUI

enum AppTab: Int, CaseIterable, Hashable {
    case bills = 0
    case accounts = 1
    case stats = 2
    case my = 3
}

struct ContentView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Namespace private var tabNS
    @State private var selectedTab: AppTab = .bills
    @State private var showQuickAdd = false
    @State private var addTapTick = 0
    @State private var saveSuccessTick = 0

    private let accentColor = Color(red: 0.06, green: 0.46, blue: 0.43)

    var body: some View {
        TabView(selection: $selectedTab) {
            LedgerHomeView()
                .tag(AppTab.bills)

            AccountsView()
                .tag(AppTab.accounts)

            StatsView()
                .tag(AppTab.stats)

            AutomationGuideView()
                .tag(AppTab.my)
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea(.container, edges: .bottom)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            floatingTabBar
        }
        .ledgerAlert(viewModel)
        .tint(accentColor)
        .sheet(isPresented: $showQuickAdd) {
            QuickAddTransactionSheet(
                initialScope: viewModel.scope,
                onSaved: { saveSuccessTick += 1 }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sensoryFeedback(.selection, trigger: selectedTab)
        .sensoryFeedback(.impact(weight: .medium), trigger: addTapTick)
        .sensoryFeedback(.success, trigger: saveSuccessTick)
    }

    private var floatingTabBar: some View {
        HStack(spacing: 4) {
            tabButton(.bills, title: "账单", icon: "list.bullet.rectangle")
            tabButton(.accounts, title: "账户", icon: "creditcard")

            Button {
                addTapTick += 1
                showQuickAdd = true
            } label: {
                Image(systemName: "plus")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 48, height: 48)
                    .background(accentColor, in: Circle())
                    .shadow(color: accentColor.opacity(0.36), radius: 8, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("快捷记一笔")
            .padding(.horizontal, 4)

            tabButton(.stats, title: "统计", icon: "chart.bar")
            tabButton(.my, title: "我的", icon: "person.circle")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 16, y: 6)
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: selectedTab)
    }

    private func tabButton(_ tab: AppTab, title: String, icon: String) -> some View {
        let active = selectedTab == tab
        return Button {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                selectedTab = tab
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(active ? accentColor : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background {
                if active {
                    Capsule()
                        .fill(accentColor.opacity(0.13))
                        .matchedGeometryEffect(id: "floatingTabPill", in: tabNS)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}


extension View {
    @MainActor func ledgerAlert(_ model: AppViewModel) -> some View {
        alert("操作未完成", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("知道了") { model.problem = nil }
        } message: { Text(model.problem ?? "") }
    }
}