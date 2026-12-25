package local.tvsideload;

import org.json.*;
import java.io.IOException;

/** The same accounts as the iPhone app (Supabase functions). */
final class Account {
    // Both values are meant to be public; the database rules are what protect the data.
    static final String URL = "https://cwqbvglaieoyzjomwhix.supabase.co";
    static final String KEY = "sb_publishable_VX4CRVh5h3Wxyerl-DUbTw_G7dAxQUx";

    static final class Refused extends Fail {
        final String code;
        Refused(String code) { super(text(code)); this.code = code; }
    }

    static String text(String code) {
        switch (code) {
            case "bad_username": return "اسم المستخدم من 3 إلى 20 خانة: حروف إنجليزية وأرقام و . _";
            case "bad_password": return "كلمة المرور 8 خانات على الأقل.";
            case "taken": return "اسم المستخدم محجوز.";
            case "bad_credentials": return "اسم المستخدم أو كلمة المرور غير صحيحة.";
            case "locked": return "محاولات كثيرة. انتظر 15 دقيقة.";
            case "closed": return "التسجيل متوقف مؤقتاً.";
            case "signed_out": return "انتهت الجلسة، سجّل الدخول من جديد.";
            default: return "حدث خطأ (" + code + ").";
        }
    }

    static JSONObject call(String function, JSONObject arguments) throws Fail {
        try {
            byte[] data = Net.http(URL + "/rest/v1/rpc/" + function,
                    arguments.toString().getBytes("UTF-8"), "application/json", KEY, 20000);
            JSONObject reply = new JSONObject(new String(data, "UTF-8"));
            if (!reply.isNull("error")) throw new Refused(reply.getString("error"));
            return reply;
        } catch (IOException e) {
            throw new Fail("تعذّر الاتصال بالخادم. تأكد من الإنترنت ثم حاول مجدداً.");
        } catch (JSONException e) {
            throw new Fail("رد غير متوقع من الخادم.");
        }
    }

    static JSONObject args(Object... pairs) {
        JSONObject o = new JSONObject();
        try {
            for (int i = 0; i < pairs.length; i += 2) o.put((String) pairs[i], pairs[i + 1]);
        } catch (JSONException e) {
            throw new IllegalArgumentException(e);
        }
        return o;
    }

    static boolean allowed(JSONObject user) {
        String status = user.optString("status");
        return status.equals("owner") || status.equals("active");
    }
}
