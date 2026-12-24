import Foundation

/// One JSON reply from luna://com.webos.appInstallService/dev/install
enum InstallStatus: Equatable {
    case progress(String)
    case installed
    case failed(String)

    static func parse(_ line: String) -> InstallStatus? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            return nil
        }
        if object["returnValue"] as? Bool == false {
            return .failed(object["errorText"] as? String ?? object["errorMessage"] as? String ?? "سبب غير معروف")
        }
        let details = object["details"] as? [String: Any]
        guard let state = details?["state"] as? String else { return nil }
        let lower = state.lowercased()
        if lower.contains("failed") {
            return .failed(details?["reason"] as? String ?? state)
        }
        if lower.hasPrefix("installed") || lower.hasPrefix("success") {
            return .installed
        }
        return .progress(state)
    }
}
