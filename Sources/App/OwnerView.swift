import SwiftUI

private func subscriptionText(_ user: AccountUser) -> String {
    let date = user.expiresAt.map {
        Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted)
    } ?? ""
    switch user.status {
    case .owner: return "المالك"
    case .active: return "مشترك حتى \(date)"
    case .pending: return "طلب جديد"
    case .expired: return "انتهى الاشتراك"
    case .blocked: return "موقوف"
    }
}

private func color(_ status: AccountUser.Status) -> Color {
    switch status {
    case .active, .owner: return .green
    case .pending: return .orange
    case .expired, .blocked: return .red
    }
}

struct OwnerView: View {
    @EnvironmentObject var account: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var users: [AccountUser] = []
    @State private var selected: AccountUser?
    @State private var choosing = false
    @State private var resetting = false
    @State private var deleting = false
    @State private var newPassword = ""
    @State private var search = ""
    @State private var error: String?

    private var shown: [AccountUser] {
        search.isEmpty ? users : users.filter { $0.username.contains(search.lowercased()) }
    }

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(.red) }
                ForEach(shown) { user in
                    Button {
                        selected = user
                        choosing = true
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(user.username).foregroundStyle(.primary)
                                Text(subscriptionText(user)).font(.caption).foregroundStyle(color(user.status))
                            }
                            Spacer()
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
                if users.isEmpty && error == nil {
                    Text("لا يوجد مستخدمون بعد").foregroundStyle(.secondary)
                }
            }
            .searchable(text: $search, prompt: "بحث")
            .refreshable { await load() }
            .task { await load() }
            .navigationTitle("لوحة المالك")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إغلاق") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .confirmationDialog(selected?.username ?? "", isPresented: $choosing,
                                titleVisibility: .visible, presenting: selected) { user in
                Button("إضافة شهر") { act("grant", user, months: 1) }
                Button("إضافة 3 أشهر") { act("grant", user, months: 3) }
                Button("إضافة سنة") { act("grant", user, months: 12) }
                if user.status == .active {
                    Button("إنهاء الاشتراك", role: .destructive) { act("revoke", user) }
                }
                Button(user.status == .blocked ? "إلغاء الإيقاف" : "إيقاف") {
                    act(user.status == .blocked ? "unblock" : "block", user)
                }
                Button("تغيير كلمة المرور") { newPassword = ""; resetting = true }
                Button("حذف الحساب", role: .destructive) { deleting = true }
            }
            .alert("كلمة مرور جديدة", isPresented: $resetting, presenting: selected) { user in
                TextField("8 خانات على الأقل", text: $newPassword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("حفظ") { act("password", user, password: newPassword) }
                Button("إلغاء", role: .cancel) {}
            }
            .alert("حذف الحساب نهائياً؟", isPresented: $deleting, presenting: selected) { user in
                Button("حذف", role: .destructive) { act("delete", user) }
                Button("إلغاء", role: .cancel) {}
            } message: { user in
                Text(user.username)
            }
        }
    }

    private func load() async {
        guard let token = account.token else { return }
        do {
            users = try await account.api.call("app_admin_list", ["p_token": token]).users ?? []
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func act(_ action: String, _ user: AccountUser, months: Int? = nil, password: String? = nil) {
        guard let token = account.token else { return }
        var arguments: [String: Any] = ["p_token": token, "p_user": user.id, "p_action": action]
        if let months { arguments["p_months"] = months }
        if let password { arguments["p_password"] = password }
        Task {
            do {
                _ = try await account.api.call("app_admin_action", arguments)
                await load()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Account row at the bottom of the TV list
struct AccountSection: View {
    @EnvironmentObject var account: AccountStore
    @State private var managing = false

    var body: some View {
        if let user = account.user {
            Section("الحساب") {
                Label {
                    VStack(alignment: .leading) {
                        Text(user.username)
                        Text(subscriptionText(user)).font(.caption).foregroundStyle(color(user.status))
                    }
                } icon: { Image(systemName: user.isOwner ? "crown.fill" : "person.circle") }
                if user.isOwner {
                    Button { managing = true } label: { Label("لوحة المالك", systemImage: "person.2.badge.gearshape") }
                        .sheet(isPresented: $managing) { OwnerView() }
                }
                Button("تسجيل الخروج", role: .destructive) { Task { await account.signOut() } }
            }
        }
    }
}
