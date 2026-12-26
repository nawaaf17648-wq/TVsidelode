import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var account: AccountStore

    var body: some View {
        TabView {
            RootView()
                .tabItem { Label("LG", systemImage: "tv") }
            SamsungRootView()
                .tabItem { Label("Samsung", systemImage: "tv.inset.filled") }
            NavigationStack {
                List {
                    AccountSection()
                    Section("تطوير :") { TelegramLink() }
                    Section {} footer: {
                        Text("الإصدار \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                    }
                }
                .navigationTitle("الحساب")
            }
            .tabItem { Label("الحساب", systemImage: "person.circle") }
            .badge(account.requests)
        }
    }
}
