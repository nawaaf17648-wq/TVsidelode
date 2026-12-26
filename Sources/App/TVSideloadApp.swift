import SwiftUI

@main
struct TVSideloadApp: App {
    @StateObject private var store = TVStore()
    @StateObject private var job = InstallJob()
    @StateObject private var account = AccountStore()
    @StateObject private var samsung = SamsungStore()
    @StateObject private var installed = InstalledStore()

    var body: some Scene {
        WindowGroup {
            GateView()
                .environmentObject(account)
                .environmentObject(samsung)
                .environmentObject(installed)
                .onAppear {
                    job.onSuccess = { tv, app in
                        installed.add(app, tv: tv)
                        let brand = samsung.tvs.contains { $0.id == tv } ? "Samsung" : "LG"
                        Task { await account.useFile(app: app.name, brand: brand) }
                    }
                }
                .tint(Theme.purple)
                .preferredColorScheme(.dark)
                .environmentObject(store)
                .environmentObject(job)
                // a file shared to the app from Files ("Share" then this app)
                .onOpenURL { job.pick(.success($0)) }
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
        }
    }
}
