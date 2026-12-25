import SwiftUI

struct MainTabView: View {
    var body: some View {
        TabView {
            RootView()
                .tabItem { Label("LG", systemImage: "tv") }
            SamsungRootView()
                .tabItem { Label("Samsung", systemImage: "tv.inset.filled") }
            NavigationStack {
                List {
                    AccountSection()
                    Section {} footer: {
                        Text("الإصدار \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                    }
                }
                .navigationTitle("الحساب")
            }
            .tabItem { Label("الحساب", systemImage: "person.circle") }
        }
    }
}
