import SwiftUI

private enum MainTab: Hashable {
    case copilot
    case history
    case settings
}

/// Interface principal limpa com 3 abas objetivas: Copiloto, Histórico e Custos & Semáforo.
struct ContentView: View {
    @StateObject private var viewModel = RideAssistantViewModel()
    @State private var activeTab: MainTab = .copilot

    var body: some View {
        TabView(selection: $activeTab) {
            NavigationView {
                CopilotTabView(viewModel: viewModel)
                    .navigationBarHidden(true)
            }
            .navigationViewStyle(.stack)
            .tabItem {
                Label("Copiloto", systemImage: "car.circle.fill")
            }
            .tag(MainTab.copilot)

            NavigationView {
                HistoryTabView(viewModel: viewModel)
                    .navigationTitle("Histórico")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .navigationViewStyle(.stack)
            .tabItem {
                Label("Histórico", systemImage: "clock.arrow.circlepath")
            }
            .tag(MainTab.history)

            NavigationView {
                SettingsTabView(viewModel: viewModel)
                    .navigationTitle("Custos & Semáforo")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .navigationViewStyle(.stack)
            .tabItem {
                Label("Ajustes", systemImage: "slider.horizontal.3")
            }
            .tag(MainTab.settings)
        }
        .preferredColorScheme(.dark)
        .accentColor(.cyan)
    }
}
