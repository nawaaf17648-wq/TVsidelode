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
                // a file shared to the app from Files ("Share" then "TV Sideload")
                .onOpenURL { job.pick(.success($0)) }
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
        }
    }
}
