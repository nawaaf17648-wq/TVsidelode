import SwiftUI
import UIKit

private var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

/// Whether version a is later than version b, comparing the dotted numbers
func isNewer(_ a: String, than b: String) -> Bool {
    a.compare(b, options: .numeric) == .orderedDescending
}

struct UpdateBanner: View {
    @EnvironmentObject var account: AccountStore

    var body: some View {
        if let latest = account.release?.ios, isNewer(latest, than: appVersion),
           let link = account.release?.iosUrl, let url = URL(string: link), url.scheme == "https" {
            Link(destination: url) {
                Label("فيه تحديث جديد \(latest) — اضغط للتحميل", systemImage: "arrow.down.circle.fill")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity)
                    .padding(10)
                    .background(Theme.purple)
                    .foregroundStyle(.white)
            }
        }
    }
}

/// Opens the developer's Telegram with the details filled in. Addresses and passphrases are left out.
struct SupportButton: View {
    @EnvironmentObject var account: AccountStore
    @Environment(\.openURL) private var openURL
    var tv: String?
    var error: String?
    @State private var copied = false

    var body: some View {
        Button {
            var lines = ["السلام عليكم، عندي مشكلة",
                         "المستخدم: \(account.user?.username ?? "")",
                         "التطبيق: آيفون \(appVersion)"]
            if let tv { lines.append("التلفاز: \(tv)") }
            if let error {
                let clean = error.replacingOccurrences(of: "[0-9]{1,3}(\\.[0-9]{1,3}){3}", with: "x.x.x.x",
                                                       options: .regularExpression)
                lines.append("الخطأ: \(clean.suffix(900))")
            }
            let text = lines.joined(separator: "\n")
            UIPasteboard.general.string = text
            copied = true
            var link = URLComponents(string: "https://t.me/n_ALruqi1")!
            link.queryItems = [URLQueryItem(name: "text", value: text)]
            if let url = link.url { openURL(url) }
        } label: {
            Label("عندي مشكلة", systemImage: "questionmark.bubble")
        }
        if copied {
            Text("انتسخت التفاصيل، إذا ما طلعت في المحادثة الصقها.").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct InstallLogView: View {
    @EnvironmentObject var account: AccountStore
    @State private var entries: [InstallEntry] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if loading { ProgressView() }
            else if entries.isEmpty && error == nil { Text("ما فيه تثبيتات بعد").foregroundStyle(.secondary) }
            ForEach(entries) { entry in
                VStack(alignment: .leading) {
                    Text(entry.username)
                    Text([entry.app ?? "تطبيق", entry.brand].compactMap { $0 }.joined(separator: " • "))
                        .font(.subheadline).foregroundStyle(.cyan)
                    HStack {
                        Text(Date(timeIntervalSince1970: TimeInterval(entry.at)),
                             format: .dateTime.day().month().hour().minute())
                        if let left = entry.filesLeft { Text("• باقي له \(left)") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("سجل التثبيت")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let token = account.token else { return }
        do {
            entries = try await account.api.call("app_admin_log", ["p_token": token]).log ?? []
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}

struct PublishView: View {
    @EnvironmentObject var account: AccountStore
    @State private var platform = "ios"
    @State private var version = ""
    @State private var link = ""
    @State private var result: String?

    var body: some View {
        Form {
            Picker("النسخة", selection: $platform) {
                Text("آيفون").tag("ios")
                Text("اندرويد").tag("android")
            }
            .pickerStyle(.segmented)
            TextField("رقم الإصدار، مثال 2.3", text: $version).keyboardType(.decimalPad)
            TextField("رابط التحميل https://", text: $link)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("نشر") { Task { await publish() } }
                .disabled(version.isEmpty || link.isEmpty)
            if let result { Text(result) }
        }
        .navigationTitle("نشر تحديث")
    }

    private func publish() async {
        guard let token = account.token else { return }
        do {
            _ = try await account.api.call("app_set_release", [
                "p_token": token, "p_platform": platform,
                "p_version": version.trimmingCharacters(in: .whitespaces),
                "p_url": link.trimmingCharacters(in: .whitespaces)
            ])
            result = "تم النشر ✅"
        } catch {
            result = error.localizedDescription
        }
    }
}
