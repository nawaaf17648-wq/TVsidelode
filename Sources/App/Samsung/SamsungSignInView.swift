import SwiftUI
import WebKit
import Network

/// Samsung's sign-in page posts the token to http://localhost:4794, so a tiny listener receives it.
final class CallbackListener {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "samsung.callback")

    func start(state: String, onSignIn: @escaping (SamsungSignIn) -> Void) throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: SamsungSignIn.port)!)
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            Self.read(connection, buffer: Data(), state: state, onSignIn: onSignIn)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private static func read(_ connection: NWConnection, buffer: Data, state: String,
                             onSignIn: @escaping (SamsungSignIn) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, finished, error in
            var buffer = buffer
            buffer.append(data ?? Data())
            if let split = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[buffer.startIndex..<split.lowerBound], as: UTF8.self).lowercased()
                let length = head.components(separatedBy: "\r\n")
                    .first { $0.hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                let body = buffer[split.upperBound...]
                if body.count >= length {
                    let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\nOK"
                    connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    if let signIn = SamsungSignIn.parse(body: String(decoding: body, as: UTF8.self), state: state) {
                        DispatchQueue.main.async { onSignIn(signIn) }
                    }
                    return
                }
            }
            if finished || error != nil || buffer.count > 1_000_000 {
                connection.cancel()
                return
            }
            read(connection, buffer: buffer, state: state, onSignIn: onSignIn)
        }
    }
}

private struct WebPage: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.load(URLRequest(url: url))
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

struct SamsungSignInView: View {
    let onSignIn: (SamsungSignIn) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var listener = CallbackListener()
    @State private var state = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("سجّل بالإيميل وكلمة المرور (الدخول بحساب Google لا يعمل هنا).")
                    .font(.footnote).padding(8)
                if let error { Text(error).foregroundStyle(.red).padding(8) }
                WebPage(url: SamsungSignIn.url(state: state))
            }
            .navigationTitle("حساب سامسونج")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
            }
            .onAppear {
                do {
                    try listener.start(state: state) { signIn in
                        onSignIn(signIn)
                        dismiss()
                    }
                } catch {
                    self.error = error.localizedDescription
                }
            }
            .onDisappear { listener.stop() }
        }
    }
}
