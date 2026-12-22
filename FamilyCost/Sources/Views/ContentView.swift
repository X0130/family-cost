import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    var body: some View {
        TabView {
            LedgerHomeView()
                .tabItem {
                    Label("账单", systemImage: "list.bullet.rectangle")
                }

            AccountsView()
                .tabItem {
                    Label("账户", systemImage: "creditcard")
                }

            StatsView()
                .tabItem {
                    Label("统计", systemImage: "chart.bar")
                }

            AutomationGuideView()
                .tabItem {
                    Label("自动记账", systemImage: "bolt.circle")
                }
        }
        .tint(Color(red: 0.06, green: 0.46, blue: 0.43))
    }
}
