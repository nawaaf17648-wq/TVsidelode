import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct AccountUser: Codable, Identifiable, Equatable {
    enum Status: String, Codable { case owner, active, pending, expired, blocked }
    var id: String
    var username: String
    var isOwner: Bool
    var filesLeft: Int?
    var requested: Bool?
    var status: Status

    var allowed: Bool { status == .owner || status == .active }
}

struct Release: Decodable, Equatable {
    var ios: String?
    var iosUrl: String?
}

struct InstallEntry: Decodable, Identifiable {
    var id: Int
    var username: String
    var app: String?
    var brand: String?
    var at: Int
    var filesLeft: Int?
}

struct AccountReply: Decodable {
    var release: Release?
    var log: [InstallEntry]?
    var error: String?
    var token: String?
    var user: AccountUser?
    var users: [AccountUser]?
}

struct AccountError: LocalizedError, Equatable {
    var code: String
    var errorDescription: String? {
        switch code {
        case "bad_username": return "اسم المستخدم من 3 إلى 20 خانة: حروف إنجليزية وأرقام و . _"
        case "bad_password": return "كلمة المرور 8 خانات على الأقل."
        case "taken": return "اسم المستخدم محجوز."
        case "bad_credentials": return "اسم المستخدم أو كلمة المرور غير صحيحة."
        case "locked": return "محاولات كثيرة. انتظر 15 دقيقة."
        case "closed": return "التسجيل متوقف مؤقتاً."
        case "signed_out": return "انتهت الجلسة، سجّل الدخول من جديد."
        case "offline": return "تعذّر الاتصال بالخادم. تأكد من الإنترنت ثم حاول مجدداً."
        default: return "حدث خطأ (\(code))."
        }
    }
}

struct AccountAPI {
    // Both values are meant to be public; the database rules are what protect the data.
    var baseURL = "https://cwqbvglaieoyzjomwhix.supabase.co"
    var key = "sb_publishable_VX4CRVh5h3Wxyerl-DUbTw_G7dAxQUx"

    func call(_ function: String, _ arguments: [String: Any]) async throws -> AccountReply {
        var request = URLRequest(url: URL(string: "\(baseURL)/rest/v1/rpc/\(function)")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: arguments)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw AccountError(code: "offline")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AccountError(code: "server \(status)") }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let reply = try decoder.decode(AccountReply.self, from: data)
        if let code = reply.error { throw AccountError(code: code) }
        return reply
    }
}
