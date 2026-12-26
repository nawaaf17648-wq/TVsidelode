import SwiftUI

struct SamsungRootView: View {
    @EnvironmentObject var store: SamsungStore
    @State private var selection: SamsungTV?
    @State private var adding = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("تلفزيونات سامسونج") {
                    ForEach(store.tvs) { tv in
                        NavigationLink(value: tv) {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(tv.name)
                                    Text("\(tv.model) • \(tv.host)").font(.caption).foregroundStyle(.secondary)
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
            .navigationTitle("Samsung")
            .toolbar { Button { adding = true } label: { Image(systemName: "plus") } }
        } detail: {
            if let selection {
                SamsungInstallView(tv: selection)
            } else {
                Text("اختر تلفازاً").foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $adding) { AddSamsungView() }
    }
}

/// What the TV itself reports on port 8001 (available without Developer mode)
private func tvInfo(host: String) async -> [String: Any]? {
    guard let url = URL(string: "http://\(host):8001/api/v2/") else { return nil }
    var request = URLRequest(url: url)
    request.timeoutInterval = 5
    guard let (data, _) = try? await URLSession.shared.data(for: request),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return json["device"] as? [String: Any]
}

struct AddSamsungView: View {
    @EnvironmentObject var store: SamsungStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = "تلفاز سامسونج"
    @State private var host = ""
    @State private var found: [String] = []
    @State private var scanning = false
    @State private var working = false
    @State private var error: String?
    private let phoneIP = LANScanner.wifiAddress() ?? "غير معروف"

    var body: some View {
        NavigationStack {
            Form {
                Section("طريقة الإعداد (مرة واحدة)") {
                    Group {
                    Text("قبل ما تبدأ: خل الجوال والتلفاز على نفس الواي فاي.")
                    Text("1- في ريموت التلفاز اضغط زر Home وافتح Apps (التطبيقات).")
                    Text("2- وأنت داخل صفحة Apps اكتب 12345. إذا الريموت ما فيه أرقام اضغط زر 123 وتطلع لك على الشاشة.")
                    Text("3- تطلع لك نافذة، خل Developer mode على On.")
                    Text("4- في خانة Host PC IP اكتب رقم جوالك هذا:")
                    Text(phoneIP).font(.title2.bold()).foregroundStyle(Theme.cyan).textSelection(.enabled)
                    }
                    Group {
                    Text("5- اضغط OK.")
                    Text("6- طوّل على زر التشغيل في الريموت لين يطفي التلفاز ويطلع شعار سامسونج. الإطفاء العادي ما يكفي.")
                    Text("7- ارجع هنا، اضغط (البحث في الشبكة) واختر رقم تلفازك، ثم اضغط (ربط).")
                    Text("8- افتح التلفاز من القائمة واضغط (تسجيل دخول سامسونج) بالإيميل وكلمة المرور (مو Google). ما عندك حساب؟ سوه من account.samsung.com")
                    Text("9- اختر ملف WGT واضغط تثبيت ✅")
                    Text("ملاحظة: تأكد إن وقت وتاريخ التلفاز صحيح.")
                    }
                }
                Section("التلفاز") {
                    TextField("الاسم", text: $name)
                    TextField("عنوان IP للتلفاز", text: $host).keyboardType(.decimalPad)
                    Button(scanning ? "جارٍ البحث…" : "البحث في الشبكة") {
                        scanning = true
                        Task {
                            found = await LANScanner.scan(port: 8001)
                            scanning = false
                            error = found.isEmpty ? "لم يُعثر على تلفاز. أدخل العنوان يدوياً." : nil
                        }
                    }
                    .disabled(scanning)
                    ForEach(found, id: \.self) { address in
                        Button(address) { host = address }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("إضافة سامسونج")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("ربط") { pair() }.disabled(host.isEmpty)
                    }
                }
            }
        }
    }

    private func pair() {
        working = true
        error = nil
        let address = host.trimmingCharacters(in: .whitespaces)
        Task {
            defer { working = false }
            let info = await tvInfo(host: address)
            if let mode = info?["developerMode"] as? String, mode != "1" {
                error = "Developer mode غير مفعّل على التلفاز."
                return
            }
            if let allowed = info?["developerIP"] as? String, !allowed.isEmpty, allowed != phoneIP {
                error = "Host PC IP في التلفاز هو \(allowed)، وعنوان جوالك \(phoneIP). صححه ثم أعد تشغيل التلفاز."
                return
            }
            do {
                let device = try await Task.detached { try SamsungInstaller(host: address).identify() }.value
                store.add(SamsungTV(name: name.isEmpty ? address : name, host: address,
                                    model: info?["modelName"] as? String ?? "Samsung", duid: device.duid))
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct SamsungInstallView: View {
    let tv: SamsungTV
    @EnvironmentObject var store: SamsungStore
    @EnvironmentObject var job: InstallJob
    @EnvironmentObject var account: AccountStore
    @State private var picking = false
    @State private var signingIn = false
    @State private var preparing = false
    @State private var verifying = false
    @State private var certificateError: String?

    private var file: URL? { job.file?.pathExtension.lowercased() == "wgt" ? job.file : nil }
    private var ready: Bool { store.identity?.duids.contains(tv.duid) == true }

    var body: some View {
        Form {
            Section("1. الشهادة") {
                if ready {
                    Label("الشهادة جاهزة لهذا التلفاز", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                } else {
                    Text("سجّل بحساب سامسونج مرة واحدة لإصدار شهادة لهذا التلفاز.")
                }
                if preparing {
                    ProgressView("جارٍ إصدار الشهادة…")
                } else {
                    Button(ready ? "تجديد الشهادة" : "تسجيل دخول سامسونج") { signingIn = true }
                        .disabled(job.isRunning)
                }
                if let certificateError {
                    Text(certificateError).foregroundStyle(.red)
                    SupportButton(tv: "Samsung \(tv.model)", error: certificateError)
                }
            }
            Section("2. الملف") {
                if let file { Label(file.lastPathComponent, systemImage: "shippingbox") }
                Button("اختيار ملف WGT") { picking = true }.disabled(job.isRunning)
                Text("أو من تطبيق الملفات: اضغط مطولاً على الملف ← مشاركة ← LG & samsung installer")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                BalanceText()
                Button(verifying ? "جارٍ التحقق…" : "تثبيت على \(tv.name)") { install() }
                    .buttonStyle(BigButtonStyle())
                    .listRowInsets(EdgeInsets())
                    .disabled(file == nil || !ready || job.isRunning || verifying || preparing)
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
        .sheet(isPresented: $signingIn) {
            SamsungSignInView { signIn in
                preparing = true
                certificateError = nil
                Task {
                    do { try await store.prepareCertificate(with: signIn) }
                    catch { certificateError = error.localizedDescription }
                    preparing = false
                }
            }
        }
    }

    private func install() {
        guard let file else { return }
        verifying = true
        let host = tv.host
        Task {
            if await account.refresh() {
                do {
                    certificateError = nil
                    let identity = try await store.repairedIdentity()
                    job.run(targetID: tv.id) { phase, isCancelled in
                        let package = try Data(contentsOf: file)
                        try SamsungInstaller(host: host).install(
                            package: package, signer: try identity.signer(), profile: identity.profile,
                            phase: phase, isCancelled: isCancelled)
                    }
                } catch {
                    certificateError = error.localizedDescription
                }
            }
            verifying = false
        }
    }
}
