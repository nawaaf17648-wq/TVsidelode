import SwiftUI

/// Shows the app only to the owner and to users with a running subscription.
struct GateView: View {
    @EnvironmentObject var account: AccountStore
    @EnvironmentObject var job: InstallJob
    @Environment(\.scenePhase) private var scenePhase
    private let timer = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            switch account.state {
            case .checking:
                Screen { ProgressView() }
            case .signedOut:
                LoginView()
            case .offline:
                Screen {
                    Message(icon: "wifi.slash", title: "لا يوجد اتصال",
                            text: "يحتاج التطبيق إلى الإنترنت للتحقق من اشتراكك.")
                    Button("إعادة المحاولة") { Task { await account.refresh() } }
                        .buttonStyle(BigButtonStyle())
                }
            case .signedIn(let user):
                if user.allowed { MainTabView() } else { LockedView(user: user) }
            }
        }
        .task { await account.refresh() }
        .onChange(of: scenePhase) { phase in
            if phase == .active && !job.isRunning { Task { await account.refresh() } }
        }
        .onReceive(timer) { _ in
            guard scenePhase == .active, !job.isRunning, account.user != nil else { return }
            Task { await account.refresh() }
        }
    }
}

private struct Screen<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 18) { content }
                    .frame(maxWidth: 420)
                    .padding(24)
                    .padding(.top, 40)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct Message: View {
    let icon: String?
    let title: String
    let text: String
    var body: some View {
        VStack(spacing: 12) {
            if let icon {
                Image(systemName: icon).font(.system(size: 56)).foregroundStyle(Theme.gradient)
            }
            Text(title).font(.title2.bold())
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
    }
}

struct LoginView: View {
    @EnvironmentObject var account: AccountStore
    @State private var username = ""
    @State private var password = ""
    @State private var registering = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Screen {
            Image("Logo").resizable().scaledToFit().frame(height: 96)
            Message(icon: nil, title: "LG & samsung installer",
                    text: registering ? "إنشاء حساب جديد" : "تسجيل الدخول")
            Group {
                TextField("اسم المستخدم (بالإنجليزي)", text: $username)
                    .textContentType(.username)
                SecureField("كلمة المرور", text: $password)
                    .textContentType(registering ? .newPassword : .password)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(14)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            if let error {
                Text(error).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            Button(busy ? "انتظر…" : registering ? "إرسال الطلب" : "دخول") { submit() }
                .buttonStyle(BigButtonStyle())
                .disabled(busy || username.isEmpty || password.isEmpty)
            Button(registering ? "عندي حساب" : "حساب جديد") {
                registering.toggle()
                error = nil
            }
        }
    }

    private func submit() {
        busy = true
        error = nil
        Task {
            do {
                try await account.authenticate(register: registering, username: username, password: password)
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

struct LockedView: View {
    let user: AccountUser
    @EnvironmentObject var account: AccountStore
    @EnvironmentObject var job: InstallJob
    @State private var waiting = false
    @State private var checked: Date?

    var body: some View {
        Screen {
            Image("Logo").resizable().scaledToFit().frame(height: 96)
            if user.status == .blocked {
                Message(icon: "nosign", title: "الحساب موقوف", text: "تواصل مع المالك.")
                TelegramLink()
            } else if waiting {
                Message(icon: "hourglass", title: "بانتظار التفعيل",
                        text: "اسم حسابك: \(user.username)\nأول ما يفعّلك المالك يفتح التطبيق.")
                if let checked {
                    Text("آخر تحديث: \(checked.formatted(date: .omitted, time: .standard))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("تحديث") {
                    Task {
                        await account.refresh()
                        checked = Date()
                    }
                }
                .buttonStyle(BigButtonStyle())
                TelegramLink()
                Button("رجوع") { waiting = false }
            } else {
                if job.state == .success {
                    Label("تم التثبيت بنجاح", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Text("مرحبًا بك").font(.largeTitle.bold())
                if user.status == .expired {
                    Text("انتهت ملفاتك، جدد اشتراكك.").foregroundStyle(.orange)
                }
                VStack(spacing: 10) {
                    Text("أسعار الباقات :").font(.headline).foregroundStyle(Theme.cyan)
                    Text("5 ملفات / 10﷼").font(.title3)
                    Text("10 ملفات / 15﷼").font(.title3)
                }
                .frame(maxWidth: .infinity)
                .padding(16)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                Button("دفعت؟ اضغط هنا عشان تنتظر تفعيلك أول بأول ✅") {
                    waiting = true
                    Task { await account.requestActivation() }
                }
                .buttonStyle(BigButtonStyle())
                Text("للاشتراك والدفع يرجى التواصل مع").foregroundStyle(.secondary)
                TelegramLink()
            }
            Button("تسجيل الخروج", role: .destructive) { Task { await account.signOut() } }
        }
    }
}
