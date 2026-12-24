import SwiftUI

@main
struct TVSideloadApp: App {
    @StateObject private var store = TVStore()
    @StateObject private var job = InstallJob()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(job)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
        }
    }
}
