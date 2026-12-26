import SwiftUI
import UIKit

/// Apps installed through this phone, per TV.
@MainActor
final class InstalledStore: ObservableObject {
    @Published private(set) var apps: [String: [AppMeta]] = [:]
    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("installed.json")

    init() {
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: [AppMeta]].self, from: data) {
            apps = saved
        }
    }

    func add(_ app: AppMeta, tv: UUID) {
        var app = app
        app.icon = app.icon.flatMap(Self.thumbnail)
        var list = apps[tv.uuidString] ?? []
        list.removeAll { $0.id == app.id }
        list.insert(app, at: 0)
        apps[tv.uuidString] = list
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(apps).write(to: file, options: .atomic)
    }

    nonisolated private static func thumbnail(_ data: Data) -> Data? {
        guard let image = UIImage(data: data), image.size.width > 0 else { return nil }
        let size = CGSize(width: 128, height: 128 * image.size.height / image.size.width)
        return UIGraphicsImageRenderer(size: size).pngData { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

struct InstalledSection: View {
    let tv: UUID
    @EnvironmentObject var installed: InstalledStore

    var body: some View {
        if let list = installed.apps[tv.uuidString], !list.isEmpty {
            Section("التطبيقات المثبتة") {
                ForEach(list) { app in
                    HStack(spacing: 12) {
                        if let data = app.icon, let image = UIImage(data: data) {
                            Image(uiImage: image).resizable().scaledToFit().frame(width: 44, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        } else {
                            Image(systemName: "app.fill").font(.system(size: 36)).frame(width: 44, height: 44)
                        }
                        Text(app.name)
                    }
                }
            }
        }
    }
}

/// "5 files left" above the install button
struct BalanceText: View {
    @EnvironmentObject var account: AccountStore

    var body: some View {
        if let user = account.user, user.status == .active {
            Text("باقي لك \(user.filesLeft ?? 0) ملفات").font(.footnote).foregroundStyle(Theme.cyan)
        }
    }
}

struct TelegramLink: View {
    var body: some View {
        Link("Telegram : @n_ALruqi1", destination: URL(string: "https://t.me/n_ALruqi1")!)
            .environment(\.layoutDirection, .leftToRight)
    }
}
