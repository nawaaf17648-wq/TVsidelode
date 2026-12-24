import Foundation

enum SideloadError: LocalizedError, Equatable {
    case unreachable(String)
    case handshake
    case hostKeyChanged
    case authentication
    case keyServer
    case invalidIPK
    case transfer(String)
    case install(String)
    case timeout
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unreachable(let host):
            return "تعذّر الوصول إلى التلفاز (\(host)). تأكد أنه يعمل وعلى نفس شبكة Wi-Fi، وأن Developer Mode مفعّل، وأنك سمحت للتطبيق بالوصول إلى الشبكة المحلية."
        case .handshake:
            return "فشل بدء اتصال SSH مع التلفاز. أعد تشغيل التلفاز ثم حاول مجدداً."
        case .hostKeyChanged:
            return "بصمة التلفاز تغيّرت. إن أعدت ضبطه أو أعدت تفعيل Developer Mode فاحذفه من القائمة وأضفه من جديد. وإلا فلا تتصل."
        case .authentication:
            return "رُفض الدخول. تحقق من رمز المرور (حساس لحالة الأحرف)، أو أعد إقران التلفاز."
        case .keyServer:
            return "تعذّر تحميل المفتاح. افتح تطبيق Developer Mode على التلفاز وفعّل Key Server."
        case .invalidIPK:
            return "الملف المختار ليس حزمة IPK صالحة."
        case .transfer(let detail):
            return "فشل نقل الملف: \(detail)"
        case .install(let reason):
            return "رفض التلفاز التثبيت: \(reason)"
        case .timeout:
            return "انتهت مهلة انتظار رد التلفاز."
        case .cancelled:
            return "أُلغيت العملية."
        }
    }
}
