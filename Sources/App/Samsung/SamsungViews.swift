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
                Section("على التلفاز (مرة واحدة)") {
                    Text("1. افتح Apps")
                    Text("2. اكتب 12345 بالريموت (أو أرقام الشاشة)")
                    Text("3. شغّل Developer mode، وفي Host PC IP اكتب: \(phoneIP)")
                        .textSelection(.enabled)
                    Text("4. أطفئ التلفاز بالضغط المطول على زر التشغيل ثم شغّله")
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
                if let certificateError { Text(certificateError).foregroundStyle(.red) }
            }
            Section("2. الملف") {
                if let file { Label(file.lastPathComponent, systemImage: "shippingbox") }
                Button("اختيار ملف WGT") { picking = true }.disabled(job.isRunning)
                Text("أو من تطبيق الملفات: اضغط مطولاً على الملف ← مشاركة ← TV Sideload")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button(verifying ? "جارٍ التحقق…" : "تثبيت على \(tv.name)") { install() }
                    .buttonStyle(BigButtonStyle())
                    .listRowInsets(EdgeInsets())
                    .disabled(file == nil || !ready || job.isRunning || verifying || preparing)
            }
            if job.targetID == tv.id || job.targetID == nil {
                InstallStatusView()
            }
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
        guard let file, let identity = store.identity else { return }
        verifying = true
        let host = tv.host
        Task {
            if await account.refresh() {
                job.run(targetID: tv.id) { phase, isCancelled in
                    let package = try Data(contentsOf: file)
                    try SamsungInstaller(host: host).install(
                        package: package, signer: try identity.signer(), profile: identity.profile,
                        phase: phase, isCancelled: isCancelled)
                }
            }
            verifying = false
        }
    }
}
