import SwiftUI

struct RootView: View {
    @EnvironmentObject var store: TVStore
    @State private var selection: SavedTV?
    @State private var adding = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("تلفزيونات LG") {
                ForEach(store.tvs) { tv in
                    NavigationLink(value: tv) {
                        Label {
                            VStack(alignment: .leading) {
                                Text(tv.name)
                                Text(tv.host).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "tv") }
                    }
                    .swipeActions {
                        Button("حذف", role: .destructive) {
                            if selection == tv { selection = nil }
                            store.remove(tv)
                        }
                    }
                }
                if store.tvs.isEmpty {
                    Text("اضغط + لإضافة تلفازك").foregroundStyle(.secondary)
                }
                }
            }
            .navigationTitle("LG")
            .toolbar {
                Button { adding = true } label: { Image(systemName: "plus") }
            }
        } detail: {
            if let selection {
                InstallView(tv: selection)
            } else {
                Text("اختر تلفازاً").foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $adding) { AddTVView() }
    }
}

struct AddTVView: View {
    @EnvironmentObject var store: TVStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = "تلفاز الصالة"
    @State private var host = ""
    @State private var passphrase = ""
    @State private var found: [String] = []
    @State private var scanning = false
    @State private var pairing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("طريقة الإعداد (مرة واحدة)") {
                    Text("1- في جوالك افتح الموقع، وروح عند الثلاث شرطات وسوي حساب جديد ( Sign in ) واحفظ المعلومات.")
                    Link("https://webostv.developer.lge.com", destination: URL(string: "https://webostv.developer.lge.com")!)
                    Text("2- في شاشتك افتح متجر التطبيقات وحمل تطبيق Developer mode.")
                    Text("3- سجل بنفس المعلومات حقت الموقع اللي فوق.")
                    Text("4- فعل أول خيار، بيطلب منك Restart للشاشة، وافق عليه.")
                    Text("5- ثاني خيار شغله ثم طفيه ثم شغله.")
                    Text("6- عبي المعلومات تحت: IP و Passphrase.")
                    Text("خلصنا، سوي إقران ✅")
                }
                Section("التلفاز") {
                    TextField("الاسم", text: $name)
                    TextField("عنوان IP", text: $host)
                        .keyboardType(.decimalPad)
                    Button(scanning ? "جارٍ البحث…" : "البحث في الشبكة") {
                        scanning = true
                        Task {
                            found = await LANScanner.scan()
                            scanning = false
                            error = found.isEmpty ? "لم يُعثر على تلفاز. أدخل العنوان يدوياً." : nil
                        }
                    }
                    .disabled(scanning)
                    ForEach(found, id: \.self) { address in
                        Button(address) { host = address }
                    }
                }
                Section("رمز المرور (حساس لحالة الأحرف)") {
                    TextField("Passphrase", text: $passphrase)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .navigationTitle("إضافة تلفاز")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if pairing {
                        ProgressView()
                    } else {
                        Button("إقران") { pair() }
                            .disabled(host.isEmpty || passphrase.isEmpty)
                    }
                }
            }
        }
    }

    private func pair() {
        pairing = true
        error = nil
        let address = host.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let credentials = try await Pairing.pair(host: address, passphrase: passphrase)
                try store.add(SavedTV(name: name.isEmpty ? address : name, host: address),
                              credentials: credentials)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            pairing = false
        }
    }
}

struct InstallView: View {
    let tv: SavedTV
    @EnvironmentObject var store: TVStore
    @EnvironmentObject var job: InstallJob
    @EnvironmentObject var account: AccountStore
    @State private var verifying = false
    @State private var picking = false

    var body: some View {
        Form {
            Section("الملف") {
                if let file = job.file, file.pathExtension.lowercased() == "ipk" {
                    Label(file.lastPathComponent, systemImage: "shippingbox")
                }
                Button("اختيار ملف IPK") { picking = true }
                    .disabled(job.isRunning)
                Text("أو من تطبيق الملفات: اضغط مطولاً على الملف ← مشاركة ← LG & samsung installer")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                BalanceText()
                Button(verifying ? "جارٍ التحقق…" : "تثبيت على \(tv.name)") {
                    verifying = true
                    Task {
                        // the subscription is checked again with the server before every install
                        if await account.refresh() {
                            job.start(tv: tv, credentials: store.credentials(for: tv))
                        }
                        verifying = false
                    }
                }
                .buttonStyle(BigButtonStyle())
                .listRowInsets(EdgeInsets())
                .disabled(job.file?.pathExtension.lowercased() != "ipk" || job.isRunning || verifying)
            }
            if job.targetID == tv.id || job.targetID == nil {
                InstallStatusView()
            }
            InstalledSection(tv: tv.id)
        }
        .navigationTitle(tv.name)
        .sheet(isPresented: $picking) {
            DocumentPicker { url in
                picking = false
                job.pick(.success(url))
            }
            .ignoresSafeArea()
        }
    }
}

struct InstallStatusView: View {
    @EnvironmentObject var job: InstallJob
    @EnvironmentObject var samsung: SamsungStore

    @ViewBuilder var body: some View {
        switch job.state {
        case .idle:
            EmptyView()
        case .running(let phase):
            Section("التقدّم") {
                switch phase {
                case .connecting:
                    ProgressView("جارٍ الاتصال…")
                case .uploading(let fraction):
                    ProgressView(value: min(fraction, 1)) {
                        Text("جارٍ النقل \(Int(fraction * 100))%")
                    }
                    Button("إلغاء", role: .destructive) { job.cancel() }
                case .installing(let detail):
                    ProgressView("جارٍ التثبيت: \(detail)")
                }
                Text("أبقِ التطبيق مفتوحاً.").font(.footnote).foregroundStyle(.secondary)
            }
        case .success:
            Label("تم التثبيت بنجاح", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failure(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
            SupportButton(tv: samsung.tvs.first { $0.id == job.targetID }.map { "Samsung \($0.model)" } ?? "LG",
                          error: message)
        }
    }
}
