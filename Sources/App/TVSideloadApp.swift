import SwiftUI

@main
struct TVSideloadApp: App {
    @StateObject private var store = TVStore()
    @StateObject private var job = InstallJob()
    @StateObject private var account = AccountStore()
    @StateObject private var samsung = SamsungStore()

    var body: some Scene {
        WindowGroup {
            GateView()
                .environmentObject(account)
                .environmentObject(samsung)
                .tint(Theme.purple)
                .preferredColorScheme(.dark)
                .environmentObject(store)
                .environmentObject(job)
                // a file shared to the app from Files ("Share" then "TV Sideload")
                .onOpenURL { job.pick(.success($0)) }
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
        }
    }
}
