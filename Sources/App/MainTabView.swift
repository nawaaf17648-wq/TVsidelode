import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var account: AccountStore

    var body: some View {
        VStack(spacing: 0) {
            UpdateBanner()
            tabs
        }
    }

    private var tabs: some View {
        TabView {
            RootView()
                .tabItem { Label("LG", systemImage: "tv") }
            SamsungRootView()
                .tabItem { Label("Samsung", systemImage: "tv.inset.filled") }
            NavigationStack {
                List {
                    AccountSection()
                    if account.user?.isOwner == true {
                        Section("أدوات المالك") {
                            NavigationLink { InstallLogView() } label: { Label("سجل التثبيت", systemImage: "list.bullet.rectangle") }
                            NavigationLink { PublishView() } label: { Label("نشر تحديث", systemImage: "megaphone") }
                        }
                    }
                    Section { SupportButton(tv: nil, error: nil) }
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
