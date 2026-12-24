import SwiftUI

enum AppTab: String, Hashable {
    case bills
    case accounts
    case stats
    case auto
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
        Group {
            switch selectedTab {
            case .bills:
                LedgerHomeView()
            case .accounts:
                AccountsView()
            case .stats:
                StatsView()
            case .auto:
                AutomationGuideView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            floatingTabBar
        }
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
            tabButton(.auto, title: "自动", icon: "bolt.circle")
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
    }
}
