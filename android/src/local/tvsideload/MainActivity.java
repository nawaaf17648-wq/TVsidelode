package local.tvsideload;

import local.tvsideload.app.R;

import android.app.*;
import android.content.*;
import android.database.Cursor;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.*;
import android.provider.OpenableColumns;
import android.text.*;
import android.view.*;
import android.webkit.*;
import android.widget.*;
import org.json.*;
import java.io.*;
import java.net.*;
import java.text.DateFormat;
import java.util.*;
import java.util.concurrent.*;

public class MainActivity extends Activity {
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final ExecutorService pool = Executors.newCachedThreadPool();
    private SharedPreferences prefs;
    private JSONObject user;
    private LinearLayout page;
    private Runnable back;
    private int tab = 0;
    private JSONObject openTv;
    private File picked;
    private volatile boolean installing, cancel;
    private String status = "";
    private int statusColor = Color.WHITE;
    private TextView statusView;
    private ServerSocket callback;
    private boolean visible, waiting, justInstalled;
    private int requests;
    private JSONObject release;

    private static final String VERSION = "1.2";

    private static final String APP = "LG & samsung installer";
    private static final String TELEGRAM = "Telegram : @n_ALruqi1";

    /** Work off the main thread; the result comes back on it. */
    private abstract class Work<T> implements Runnable {
        abstract T work() throws Exception;
        abstract void done(T result);
        void failed(Exception e) { alert(message(e)); }
        public void run() {
            pool.execute(new Runnable() {
                public void run() {
                    try {
                        final T result = work();
                        ui.post(new Runnable() {
                            public void run() { if (!isDestroyed()) done(result); }
                        });
                    } catch (final Exception e) {
                        ui.post(new Runnable() {
                            public void run() { if (!isDestroyed()) failed(e); }
                        });
                    }
                }
            });
        }
    }

    private static String message(Exception e) {
        return e instanceof Fail ? e.getMessage() : "حدث خطأ: " + e.getMessage();
    }

    private final Runnable tick = new Runnable() {
        public void run() {
            if (visible && !installing && user != null) refresh(false);
            ui.postDelayed(this, 20000);
        }
    };

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        prefs = getSharedPreferences("app", MODE_PRIVATE);
        getWindow().getDecorView().setLayoutDirection(View.LAYOUT_DIRECTION_RTL);
        refresh(true);
        receive(getIntent());
        ui.postDelayed(tick, 20000);
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        receive(intent);
    }

    @Override protected void onResume() {
        super.onResume();
        visible = true;
        if (user != null && !installing) refresh(false);
    }

    @Override protected void onPause() {
        visible = false;
        super.onPause();
    }

    @Override protected void onDestroy() {
        ui.removeCallbacks(tick);
        stopCallback();
        cancel = true;
        super.onDestroy();
    }

    @Override public void onBackPressed() {
        if (installing) return;
        if (back != null) back.run();
        else super.onBackPressed();
    }

    private void alert(String text) {
        new AlertDialog.Builder(this).setMessage(text).setPositiveButton("حسناً", null).show();
    }

    // MARK: page layout

    private void newPage(String title, Runnable onBack) {
        back = onBack;
        statusView = null;
        stopCallback();
        ScrollView scroll = new ScrollView(this);
        scroll.setBackground(new GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM, new int[]{0xFF1A1238, 0xFF08080F}));
        scroll.setFillViewport(true);
        page = Ui.column(this);
        int pad = Ui.dp(this, 20);
        page.setPadding(pad, pad, pad, pad);
        scroll.addView(page);
        setContentView(scroll);
        if (onBack != null) Ui.link(page, "→ رجوع", new Runnable() {
            public void run() { if (!installing) back.run(); }
        });
        if (title != null) Ui.text(page, title, 26, Color.WHITE);
    }

    private void tabs() {
        LinearLayout row = new LinearLayout(this);
        String[] names = {"LG", "Samsung", requests > 0 ? "الحساب (" + requests + ")" : "الحساب"};
        for (int i = 0; i < names.length; i++) {
            final int index = i;
            TextView t = new TextView(this);
            t.setText(names[i]);
            t.setTextSize(17);
            t.setGravity(Gravity.CENTER);
            t.setTextColor(i == tab ? Ui.PURPLE : Ui.GREY);
            t.setPadding(0, Ui.dp(this, 10), 0, Ui.dp(this, 10));
            t.setOnClickListener(Ui.click(new Runnable() {
                public void run() {
                    if (installing) return;
                    tab = index;
                    home();
                }
            }));
            row.addView(t, new LinearLayout.LayoutParams(0, -2, 1));
        }
        Ui.add(page, row);
    }

    private void home() {
        openTv = null;
        newPage(null, null);
        updateBanner();
        tabs();
        if (tab == 2) accountTab();
        else tvList(tab == 1);
    }

    // MARK: account

    private String token() { return prefs.getString("token", null); }

    private void refresh(final boolean first) {
        if (token() == null) {
            loginScreen(false);
            return;
        }
        if (first) {
            newPage(null, null);
            Ui.center(page, "جارٍ التحقق…", 18, Ui.GREY);
        }
        new Work<JSONObject>() {
            int count;
            JSONObject latest;
            JSONObject work() throws Exception {
                try {
                    latest = Account.call("app_version", Account.args()).getJSONObject("release");
                } catch (Exception ignored) {
                    // the update notice is optional
                }
                settle();
                JSONObject result = Account.call("app_me", Account.args("p_token", token())).getJSONObject("user");
                if (result.optBoolean("is_owner")) count = waitingUsers();
                return result;
            }
            void done(JSONObject result) {
                boolean changed = count != requests || (latest != null && !String.valueOf(latest).equals(String.valueOf(release)));
                if (latest != null) release = latest;
                if (count > requests) Toast.makeText(MainActivity.this, "فيه " + count + " حساب ينتظر التفعيل", Toast.LENGTH_LONG).show();
                requests = count;
                apply(result, first || (changed && back == null && openTv == null));
            }
            void failed(Exception e) { accountFailed(e); }
        }.run();
    }

    private int waitingUsers() {
        try {
            JSONArray users = Account.call("app_admin_list", Account.args("p_token", token())).getJSONArray("users");
            int count = 0;
            for (int i = 0; i < users.length(); i++) {
                String state = users.getJSONObject(i).optString("status");
                if (state.equals("pending") || state.equals("expired")) count++;
            }
            return count;
        } catch (Exception e) {
            return requests;
        }
    }

    /** Whether version a is later than version b, comparing the dotted numbers. */
    private static boolean newer(String a, String b) {
        String[] x = a.split("\\."), y = b.split("\\.");
        try {
            for (int i = 0; i < Math.max(x.length, y.length); i++) {
                int m = i < x.length ? Integer.parseInt(x[i]) : 0, n = i < y.length ? Integer.parseInt(y[i]) : 0;
                if (m != n) return m > n;
            }
        } catch (NumberFormatException ignored) { }
        return false;
    }

    private void updateBanner() {
        if (release == null || !newer(release.optString("android"), VERSION)) return;
        LinearLayout card = Ui.card(page);
        Ui.center(card, "فيه تحديث جديد " + release.optString("android") + " 🎉", 17, Ui.CYAN);
        Ui.big(card, "تحميل التحديث", new Runnable() {
            public void run() { open(release.optString("android_url")); }
        });
    }

    /** Opens the developer's Telegram with the details filled in. Addresses and passphrases are left out. */
    private void report(String tv, String error) {
        StringBuilder text = new StringBuilder("السلام عليكم، عندي مشكلة\nالمستخدم: ")
                .append(user == null ? "" : user.optString("username"))
                .append("\nالتطبيق: اندرويد ").append(VERSION);
        if (tv != null) text.append("\nالتلفاز: ").append(tv);
        if (error != null) {
            String clean = error.replaceAll("[0-9]{1,3}(\\.[0-9]{1,3}){3}", "x.x.x.x");
            text.append("\nالخطأ: ").append(clean.substring(Math.max(0, clean.length() - 900)));
        }
        ((android.content.ClipboardManager) getSystemService(CLIPBOARD_SERVICE))
                .setPrimaryClip(ClipData.newPlainText("report", text.toString()));
        Toast.makeText(this, "انتسخت التفاصيل، إذا ما طلعت في المحادثة الصقها", Toast.LENGTH_LONG).show();
        open("https://t.me/n_ALruqi1?text=" + Uri.encode(text.toString()));
    }

    /** Takes the files for finished installs off the balance, also ones made while offline. */
    private synchronized void settle() throws Exception {
        String key = "owed:" + prefs.getString("userId", "");
        while (prefs.getInt(key, 0) > 0 && token() != null) {
            useFile(Account.args("p_token", token()));
            prefs.edit().putInt(key, prefs.getInt(key, 0) - 1).commit();
        }
        String queue = "queue:" + prefs.getString("userId", "");
        while (token() != null) {
            JSONArray waiting = new JSONArray(prefs.getString(queue, "[]"));
            if (waiting.length() == 0) break;
            JSONObject item = waiting.getJSONObject(0);
            useFile(Account.args("p_token", token(), "p_app", item.optString("app"), "p_brand", item.optString("brand")));
            waiting.remove(0);
            prefs.edit().putString(queue, waiting.toString()).commit();
        }
    }

    private void useFile(JSONObject arguments) throws Fail {
        try {
            Account.call("app_use_file", arguments);
        } catch (Fail e) {
            // the database has not had update-features.sql yet
            if (!e.getMessage().contains("(404)")) throw e;
            Account.call("app_use_file", Account.args("p_token", token()));
        }
    }

    /** Shows the locked screen or the app, depending on the subscription. */
    private void apply(JSONObject result, boolean redraw) {
        boolean wasAllowed = user != null && Account.allowed(user);
        user = result;
        prefs.edit().putString("userId", user.optString("id")).apply();
        if (!Account.allowed(user)) {
            if (waiting) waitingScreen();
            else lockedScreen();
        } else if (redraw || !wasAllowed) {
            waiting = false;
            justInstalled = false;
            home();
        }
    }

    private void accountFailed(Exception e) {
        if (e instanceof Account.Refused && ((Account.Refused) e).code.equals("signed_out")) {
            prefs.edit().remove("token").apply();
            user = null;
            loginScreen(false);
            return;
        }
        user = null;
        newPage("لا يوجد اتصال", null);
        Ui.text(page, "يحتاج التطبيق إلى الإنترنت للتحقق من اشتراكك.", 16, Ui.GREY);
        Ui.big(page, "إعادة المحاولة", new Runnable() {
            public void run() { refresh(true); }
        });
    }

    private void loginScreen(final boolean registering) {
        newPage(null, null);
        logo();
        Ui.center(page, APP, 24, Color.WHITE);
        Ui.center(page, registering ? "إنشاء حساب جديد" : "تسجيل الدخول", 17, Ui.GREY);
        final EditText name = Ui.field(page, "اسم المستخدم (بالإنجليزي)", "", InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        final EditText password = Ui.field(page, "كلمة المرور", "", InputType.TYPE_TEXT_VARIATION_PASSWORD);
        final Button[] send = new Button[1];
        send[0] = Ui.big(page, registering ? "إرسال الطلب" : "دخول", new Runnable() {
            public void run() {
                Ui.enable(send[0], false);
                final String u = name.getText().toString().trim(), p = password.getText().toString();
                new Work<JSONObject>() {
                    JSONObject work() throws Exception {
                        return Account.call(registering ? "app_register" : "app_login",
                                Account.args("p_username", u, "p_password", p));
                    }
                    void done(JSONObject reply) {
                        prefs.edit().putString("token", reply.optString("token")).apply();
                        JSONObject result = reply.optJSONObject("user");
                        if (result != null) apply(result, true);
                    }
                    void failed(Exception e) {
                        Ui.enable(send[0], true);
                        alert(message(e));
                    }
                }.run();
            }
        });
        Ui.link(page, registering ? "عندي حساب" : "حساب جديد", new Runnable() {
            public void run() { loginScreen(!registering); }
        });
    }

    private void logo() {
        ImageView image = new ImageView(this);
        image.setImageResource(R.drawable.icon);
        page.addView(image, new LinearLayout.LayoutParams(-1, Ui.dp(this, 96)));
    }

    private void open(String url) {
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url)));
        } catch (ActivityNotFoundException e) {
            alert(url);
        }
    }

    private void telegram(LinearLayout parent) {
        TextView t = Ui.link(parent, TELEGRAM, new Runnable() {
            public void run() { open("https://t.me/n_ALruqi1"); }
        });
        t.setTextDirection(View.TEXT_DIRECTION_LTR);
        t.setTextAlignment(View.TEXT_ALIGNMENT_CENTER);
    }

    private void lockedScreen() {
        newPage(null, null);
        logo();
        String state = user.optString("status");
        if (state.equals("blocked")) {
            Ui.center(page, "الحساب موقوف", 24, Color.WHITE);
            Ui.center(page, "تواصل مع المالك.", 16, Ui.GREY);
            telegram(page);
        } else {
            if (justInstalled) Ui.center(page, "✓ تم التثبيت بنجاح", 18, Ui.GREEN);
            Ui.center(page, "مرحبًا بك", 28, Color.WHITE);
            if (state.equals("expired")) Ui.center(page, "انتهت ملفاتك، جدد اشتراكك.", 16, Ui.ORANGE);
            LinearLayout prices = Ui.card(page);
            Ui.center(prices, "أسعار الباقات :", 18, Ui.CYAN);
            Ui.center(prices, "5 ملفات / 10﷼", 20, Color.WHITE);
            Ui.center(prices, "10 ملفات / 15﷼", 20, Color.WHITE);
            Ui.big(page, "دفعت؟ اضغط هنا عشان تنتظر تفعيلك أول بأول ✅", new Runnable() {
                public void run() { paid(); }
            });
            Ui.center(page, "للاشتراك والدفع يرجى التواصل مع", 16, Ui.GREY);
            telegram(page);
        }
        Ui.link(page, "تسجيل الخروج", new Runnable() {
            public void run() { signOut(); }
        });
    }

    private void paid() {
        waiting = true;
        waitingScreen();
        new Work<Object>() {
            Object work() throws Exception { return Account.call("app_request", Account.args("p_token", token())); }
            void done(Object result) { }
        }.run();
    }

    private void waitingScreen() {
        newPage(null, new Runnable() {
            public void run() {
                waiting = false;
                lockedScreen();
            }
        });
        logo();
        Ui.center(page, "بانتظار التفعيل ⏳", 24, Color.WHITE);
        Ui.center(page, "اسم حسابك: " + user.optString("username"), 18, Ui.CYAN);
        Ui.center(page, "أول ما يفعّلك المالك يفتح التطبيق.", 15, Ui.GREY);
        Ui.center(page, "آخر تحديث: " + DateFormat.getTimeInstance().format(new Date()), 13, Ui.GREY);
        Ui.big(page, "تحديث", new Runnable() {
            public void run() { refresh(true); }
        });
        telegram(page);
    }

    private void signOut() {
        final String old = token();
        prefs.edit().remove("token").apply();
        user = null;
        waiting = justInstalled = false;
        requests = 0;
        loginScreen(false);
        new Work<Object>() {
            Object work() throws Exception { return Account.call("app_logout", Account.args("p_token", old)); }
            void done(Object result) { }
            void failed(Exception e) { }
        }.run();
    }

    private static String subscription(JSONObject u) {
        String text;
        switch (u.optString("status")) {
            case "owner": return "المالك";
            case "active": text = "باقي " + u.optInt("files_left") + " ملفات"; break;
            case "pending": text = "طلب جديد"; break;
            case "expired": text = "انتهت ملفاته"; break;
            default: return "موقوف";
        }
        return u.optBoolean("requested") ? text + " • يقول إنه دفع" : text;
    }

    private static int colorOf(JSONObject u) {
        String s = u.optString("status");
        return s.equals("active") || s.equals("owner") ? Ui.GREEN : s.equals("pending") ? Ui.ORANGE : Ui.RED;
    }

    private void accountTab() {
        LinearLayout card = Ui.card(page);
        Ui.text(card, user.optString("username"), 20, Color.WHITE);
        Ui.text(card, subscription(user), 15, colorOf(user));
        if (user.optBoolean("is_owner")) Ui.big(page, requests > 0 ? "لوحة المالك (" + requests + " ينتظر)" : "لوحة المالك", new Runnable() {
            public void run() { owner(); }
        });
        if (user.optBoolean("is_owner")) {
            Ui.big(page, "سجل التثبيت", new Runnable() {
                public void run() { installLog(); }
            });
            Ui.big(page, "نشر تحديث", new Runnable() {
                public void run() { publish(); }
            });
        }
        Ui.big(page, "عندي مشكلة", new Runnable() {
            public void run() { report(null, null); }
        });
        Ui.link(page, "تسجيل الخروج", new Runnable() {
            public void run() { signOut(); }
        });
        Ui.text(page, "تطوير :", 14, Ui.GREY);
        telegram(page);
        Ui.text(page, "الإصدار " + VERSION, 12, Ui.GREY);
    }

    private void owner() {
        newPage("لوحة المالك", new Runnable() {
            public void run() { home(); }
        });
        final TextView loading = Ui.text(page, "جارٍ التحميل…", 15, Ui.GREY);
        final LinearLayout list = Ui.add(page, Ui.column(this));
        new Work<JSONArray>() {
            JSONArray work() throws Exception {
                return Account.call("app_admin_list", Account.args("p_token", token())).getJSONArray("users");
            }
            void done(JSONArray users) {
                loading.setText(users.length() == 0 ? "لا يوجد مستخدمون بعد" : "اضغط على المستخدم");
                for (int i = 0; i < users.length(); i++) {
                    final JSONObject u = users.optJSONObject(i);
                    LinearLayout card = Ui.card(list);
                    Ui.text(card, u.optString("username"), 17, Color.WHITE);
                    Ui.text(card, subscription(u), 13, colorOf(u));
                    card.setOnClickListener(Ui.click(new Runnable() {
                        public void run() { userMenu(u); }
                    }));
                }
            }
            void failed(Exception e) { loading.setText(message(e)); }
        }.run();
    }

    private void installLog() {
        newPage("سجل التثبيت", new Runnable() {
            public void run() { home(); }
        });
        final TextView loading = Ui.text(page, "جارٍ التحميل…", 15, Ui.GREY);
        final LinearLayout list = Ui.add(page, Ui.column(this));
        new Work<JSONArray>() {
            JSONArray work() throws Exception {
                return Account.call("app_admin_log", Account.args("p_token", token())).getJSONArray("log");
            }
            void done(JSONArray log) {
                loading.setText(log.length() == 0 ? "ما فيه تثبيتات بعد" : "آخر " + log.length() + " عملية");
                for (int i = 0; i < log.length(); i++) {
                    JSONObject entry = log.optJSONObject(i);
                    LinearLayout card = Ui.card(list);
                    Ui.text(card, entry.optString("username"), 17, Color.WHITE);
                    String app = entry.isNull("app") ? "تطبيق" : entry.optString("app");
                    String brand = entry.isNull("brand") ? "" : " • " + entry.optString("brand");
                    Ui.text(card, app + brand, 14, Ui.CYAN);
                    String left = entry.isNull("files_left") ? "" : " • باقي له " + entry.optInt("files_left");
                    Ui.text(card, DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT)
                            .format(new Date(entry.optLong("at") * 1000)) + left, 12, Ui.GREY);
                }
            }
            void failed(Exception e) { loading.setText(message(e)); }
        }.run();
    }

    private void publish() {
        new AlertDialog.Builder(this).setTitle("تحديث لأي نسخة؟")
                .setItems(new String[]{"آيفون", "اندرويد"}, new DialogInterface.OnClickListener() {
                    public void onClick(DialogInterface d, int which) { publish(which == 0 ? "ios" : "android"); }
                }).show();
    }

    private void publish(final String platform) {
        LinearLayout fields = Ui.column(this);
        final EditText version = Ui.field(fields, "رقم الإصدار، مثال 1.3", "", InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        final EditText link = Ui.field(fields, "رابط التحميل https://", "", InputType.TYPE_TEXT_VARIATION_URI);
        new AlertDialog.Builder(this).setTitle("نشر تحديث").setView(fields)
                .setPositiveButton("نشر", new DialogInterface.OnClickListener() {
                    public void onClick(DialogInterface d, int w) {
                        new Work<Object>() {
                            Object work() throws Exception {
                                return Account.call("app_set_release", Account.args("p_token", token(), "p_platform", platform,
                                        "p_version", version.getText().toString().trim(),
                                        "p_url", link.getText().toString().trim()));
                            }
                            void done(Object result) { alert("تم النشر ✅"); }
                        }.run();
                    }
                }).setNegativeButton("إلغاء", null).show();
    }

    private void userMenu(final JSONObject u) {
        final boolean blocked = u.optString("status").equals("blocked");
        final boolean active = u.optString("status").equals("active");
        final List<String> labels = new ArrayList<>(Arrays.asList("إضافة 5 ملفات", "إضافة 10 ملفات", "إضافة 15 ملف", "إضافة 20 ملف",
                blocked ? "إلغاء الإيقاف" : "إيقاف", "تغيير كلمة المرور", "حذف الحساب"));
        if (active) labels.add("إنهاء الاشتراك");
        new AlertDialog.Builder(this).setTitle(u.optString("username"))
                .setItems(labels.toArray(new String[0]), new DialogInterface.OnClickListener() {
                    public void onClick(DialogInterface d, int which) {
                        if (which < 4) act(u, "grant", "p_files", (which + 1) * 5);
                        else if (which == 4) act(u, blocked ? "unblock" : "block", null, null);
                        else if (which == 5) askPassword(u);
                        else if (which == 6) confirmDelete(u);
                        else act(u, "revoke", null, null);
                    }
                }).show();
    }

    private void askPassword(final JSONObject u) {
        final EditText input = new EditText(this);
        input.setHint("8 خانات على الأقل");
        new AlertDialog.Builder(this).setTitle("كلمة مرور جديدة").setView(input)
                .setPositiveButton("حفظ", new DialogInterface.OnClickListener() {
                    public void onClick(DialogInterface d, int w) {
                        act(u, "password", "p_password", input.getText().toString());
                    }
                }).setNegativeButton("إلغاء", null).show();
    }

    private void confirmDelete(final JSONObject u) {
        new AlertDialog.Builder(this).setTitle("حذف الحساب نهائياً؟").setMessage(u.optString("username"))
                .setPositiveButton("حذف", new DialogInterface.OnClickListener() {
                    public void onClick(DialogInterface d, int w) { act(u, "delete", null, null); }
                }).setNegativeButton("إلغاء", null).show();
    }

    private void act(final JSONObject u, final String action, final String key, final Object value) {
        new Work<Object>() {
            Object work() throws Exception {
                JSONObject a = Account.args("p_token", token(), "p_user", u.optString("id"), "p_action", action);
                if (key != null) a.put(key, value);
                return Account.call("app_admin_action", a);
            }
            void done(Object result) { owner(); }
        }.run();
    }

    // MARK: TVs

    private JSONArray tvs(boolean samsung) {
        try {
            return new JSONArray(prefs.getString(samsung ? "tizenTvs" : "lgTvs", "[]"));
        } catch (JSONException e) {
            return new JSONArray();
        }
    }

    private void saveTvs(boolean samsung, JSONArray list) {
        prefs.edit().putString(samsung ? "tizenTvs" : "lgTvs", list.toString()).apply();
    }

    /** The list without the TV at this address. */
    private JSONArray without(boolean samsung, String host) {
        JSONArray list = tvs(samsung), kept = new JSONArray();
        for (int i = 0; i < list.length(); i++) {
            if (!list.optJSONObject(i).optString("host").equals(host)) kept.put(list.optJSONObject(i));
        }
        return kept;
    }

    private void tvList(final boolean samsung) {
        Ui.text(page, samsung ? "تلفزيونات سامسونج" : "تلفزيونات LG", 22, Color.WHITE);
        JSONArray list = tvs(samsung);
        for (int i = 0; i < list.length(); i++) {
            final JSONObject tv = list.optJSONObject(i);
            LinearLayout card = Ui.card(page);
            Ui.text(card, tv.optString("name"), 18, Color.WHITE);
            Ui.text(card, tv.optString("model") + " " + tv.optString("host"), 13, Ui.GREY);
            card.setOnClickListener(Ui.click(new Runnable() {
                public void run() {
                    status = "";
                    installScreen(samsung, tv);
                }
            }));
            card.setOnLongClickListener(new View.OnLongClickListener() {
                public boolean onLongClick(View v) {
                    new AlertDialog.Builder(MainActivity.this).setMessage("حذف " + tv.optString("name") + "؟")
                            .setPositiveButton("حذف", new DialogInterface.OnClickListener() {
                                public void onClick(DialogInterface d, int w) {
                                    saveTvs(samsung, without(samsung, tv.optString("host")));
                                    home();
                                }
                            }).setNegativeButton("إلغاء", null).show();
                    return true;
                }
            });
        }
        if (list.length() == 0) Ui.text(page, "ما فيه تلفاز مضاف.", 15, Ui.GREY);
        else Ui.text(page, "للحذف: اضغط مطولاً على التلفاز.", 12, Ui.GREY);
        Ui.big(page, "+ إضافة تلفاز", new Runnable() {
            public void run() { addTv(samsung); }
        });
    }

    private void addTv(final boolean samsung) {
        newPage(samsung ? "إضافة سامسونج" : "إضافة LG", new Runnable() {
            public void run() { home(); }
        });
        LinearLayout steps = Ui.card(page);
        final String phone = Net.wifiAddress() == null ? "غير معروف" : Net.wifiAddress();
        if (samsung) {
            Ui.text(steps, "طريقة الإعداد (مرة واحدة)", 18, Ui.CYAN);
            step(steps, "قبل ما تبدأ: خل الجوال والتلفاز على نفس الواي فاي.");
            step(steps, "1- في ريموت التلفاز اضغط زر Home وافتح Apps (التطبيقات).");
            step(steps, "2- وأنت داخل صفحة Apps اكتب 12345. إذا الريموت ما فيه أرقام اضغط زر 123 وتطلع لك على الشاشة.");
            step(steps, "3- تطلع لك نافذة، خل Developer mode على On.");
            step(steps, "4- في خانة Host PC IP اكتب رقم جوالك هذا:");
            Ui.center(steps, phone, 26, Ui.CYAN).setTextIsSelectable(true);
            step(steps, "5- اضغط OK.");
            step(steps, "6- طوّل على زر التشغيل في الريموت لين يطفي التلفاز ويطلع شعار سامسونج. الإطفاء العادي ما يكفي.");
            step(steps, "7- ارجع هنا، اضغط (البحث في الشبكة) واختر رقم تلفازك، ثم اضغط (ربط).");
            step(steps, "8- افتح التلفاز من القائمة واضغط (تسجيل دخول سامسونج) بالإيميل وكلمة المرور (مو Google). ما عندك حساب؟ سوه من account.samsung.com");
            step(steps, "9- اختر ملف WGT واضغط تثبيت ✅");
            step(steps, "ملاحظة: تأكد إن وقت وتاريخ التلفاز صحيح.");
        } else {
            Ui.text(steps, "طريقة الإعداد (مرة واحدة)", 18, Ui.CYAN);
            step(steps, "1- في جوالك افتح الموقع، وروح عند الثلاث شرطات وسوي حساب جديد ( Sign in ) واحفظ المعلومات.");
            Ui.link(steps, "https://webostv.developer.lge.com", new Runnable() {
                public void run() { open("https://webostv.developer.lge.com"); }
            });
            step(steps, "2- في شاشتك افتح متجر التطبيقات وحمل تطبيق Developer mode.");
            step(steps, "3- سجل بنفس المعلومات حقت الموقع اللي فوق.");
            step(steps, "4- فعل أول خيار، بيطلب منك Restart للشاشة، وافق عليه.");
            step(steps, "5- ثاني خيار شغله ثم طفيه ثم شغله.");
            step(steps, "6- عبي المعلومات تحت: IP و Passphrase.");
            step(steps, "خلصنا، سوي إقران ✅");
        }
        final EditText name = Ui.field(page, "الاسم", samsung ? "تلفاز سامسونج" : "تلفاز الصالة", 0);
        final EditText host = Ui.field(page, "عنوان IP للتلفاز", "", InputType.TYPE_TEXT_VARIATION_URI);
        final LinearLayout found = Ui.column(this);
        final TextView[] search = new TextView[1];
        search[0] = Ui.link(page, "البحث في الشبكة", new Runnable() {
            public void run() {
                search[0].setText("جارٍ البحث…");
                new Work<List<String>>() {
                    List<String> work() throws Exception { return Net.scan(samsung ? 8001 : 9922); }
                    void done(List<String> hosts) {
                        search[0].setText("البحث في الشبكة");
                        found.removeAllViews();
                        for (final String h : hosts) Ui.link(found, h, new Runnable() {
                            public void run() { host.setText(h); }
                        });
                        if (hosts.isEmpty()) Ui.text(found, "لم يُعثر على تلفاز. أدخل العنوان يدوياً.", 14, Ui.RED);
                    }
                }.run();
            }
        });
        Ui.add(page, found);
        final EditText passphrase = samsung ? null
                : Ui.field(page, "رمز المرور (حساس لحالة الأحرف)", "", InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        final Button[] save = new Button[1];
        save[0] = Ui.big(page, samsung ? "ربط" : "إقران", new Runnable() {
            public void run() {
                final String address = host.getText().toString().trim();
                final String code = passphrase == null ? "" : passphrase.getText().toString().trim();
                final String title = name.getText().toString().trim();
                if (!address.matches("[0-9]{1,3}(\\.[0-9]{1,3}){3}") || (!samsung && code.isEmpty())) {
                    alert("أكمل عنوان التلفاز" + (samsung ? "." : " ورمز المرور."));
                    return;
                }
                Ui.enable(save[0], false);
                save[0].setText("جارٍ الربط…");
                new Work<JSONObject>() {
                    JSONObject work() throws Exception {
                        JSONObject tv = new JSONObject().put("name", title.isEmpty() ? address : title).put("host", address);
                        if (samsung) {
                            String model = "Samsung";
                            try {
                                byte[] data = Net.http("http://" + address + ":8001/api/v2/", null, null, null, 5000);
                                model = new JSONObject(new String(data, "UTF-8")).getJSONObject("device").optString("modelName", model);
                            } catch (Exception ignored) { }
                            tv.put("model", model).put("duid", Tizen.duid(address));
                        } else {
                            String pem = Lg.downloadKey(address);
                            Lg.Connection c = Lg.connect(address, pem, code, null);
                            c.session.disconnect();
                            tv.put("pem", pem).put("pass", code).put("hostKey", c.hostKey);
                        }
                        return tv;
                    }
                    void done(JSONObject tv) {
                        saveTvs(samsung, without(samsung, address).put(tv));
                        home();
                    }
                    void failed(Exception e) {
                        Ui.enable(save[0], true);
                        save[0].setText(samsung ? "ربط" : "إقران");
                        alert(message(e));
                    }
                }.run();
            }
        });
    }

    private void step(LinearLayout parent, String text) {
        Ui.text(parent, text, 15, Color.WHITE);
    }

    // MARK: installed apps

    private JSONArray installed(boolean samsung, JSONObject tv) {
        try {
            return new JSONArray(prefs.getString("installed:" + samsung + ":" + tv.optString("host"), "[]"));
        } catch (JSONException e) {
            return new JSONArray();
        }
    }

    private void remember(boolean samsung, JSONObject tv, Meta meta) throws JSONException {
        JSONObject app = new JSONObject().put("id", meta.id).put("name", meta.name);
        if (meta.icon != null) app.put("icon", android.util.Base64.encodeToString(meta.icon, android.util.Base64.NO_WRAP));
        JSONArray old = installed(samsung, tv), list = new JSONArray().put(app);
        for (int i = 0; i < old.length(); i++) {
            if (!old.getJSONObject(i).optString("id").equals(meta.id)) list.put(old.getJSONObject(i));
        }
        prefs.edit().putString("installed:" + samsung + ":" + tv.optString("host"), list.toString()).apply();
    }

    private void installedList(boolean samsung, JSONObject tv) {
        JSONArray list = installed(samsung, tv);
        if (list.length() == 0) return;
        Ui.text(page, "التطبيقات المثبتة", 18, Color.WHITE);
        for (int i = 0; i < list.length(); i++) {
            JSONObject app = list.optJSONObject(i);
            LinearLayout card = Ui.card(page);
            card.setOrientation(LinearLayout.HORIZONTAL);
            card.setGravity(Gravity.CENTER_VERTICAL);
            ImageView image = new ImageView(this);
            android.graphics.Bitmap bitmap = null;
            if (app.has("icon")) {
                byte[] data = android.util.Base64.decode(app.optString("icon"), android.util.Base64.DEFAULT);
                android.graphics.BitmapFactory.Options options = new android.graphics.BitmapFactory.Options();
                options.inJustDecodeBounds = true;
                android.graphics.BitmapFactory.decodeByteArray(data, 0, data.length, options);
                options.inSampleSize = Math.max(1, options.outWidth / 128);
                options.inJustDecodeBounds = false;
                bitmap = android.graphics.BitmapFactory.decodeByteArray(data, 0, data.length, options);
            }
            if (bitmap != null) image.setImageBitmap(bitmap);
            else image.setImageResource(R.drawable.icon);
            card.addView(image, new LinearLayout.LayoutParams(Ui.dp(this, 48), Ui.dp(this, 48)));
            TextView name = new TextView(this);
            name.setText(app.optString("name"));
            name.setTextSize(16);
            name.setTextColor(Color.WHITE);
            name.setPadding(Ui.dp(this, 12), 0, Ui.dp(this, 12), 0);
            card.addView(name);
        }
    }

    // MARK: install

    private JSONObject identity() {
        try {
            String saved = prefs.getString("identity", null);
            return saved == null ? null : new JSONObject(saved);
        } catch (JSONException e) {
            return null;
        }
    }

    private boolean certificateReady(JSONObject tv) {
        JSONObject identity = identity();
        if (identity == null) return false;
        JSONArray duids = identity.optJSONArray("duids");
        for (int i = 0; duids != null && i < duids.length(); i++) {
            if (duids.optString(i).equals(tv.optString("duid"))) return true;
        }
        return false;
    }

    private void installScreen(final boolean samsung, final JSONObject tv) {
        openTv = tv;
        tab = samsung ? 1 : 0;
        newPage(tv.optString("name"), new Runnable() {
            public void run() { home(); }
        });
        final String extension = samsung ? ".wgt" : ".ipk";
        boolean ready = !samsung || certificateReady(tv);
        if (samsung) {
            LinearLayout card = Ui.card(page);
            Ui.text(card, "1. الشهادة", 13, Ui.GREY);
            Ui.text(card, ready ? "✓ الشهادة جاهزة لهذا التلفاز" : "سجّل بحساب سامسونج مرة واحدة لإصدار شهادة لهذا التلفاز.",
                    16, ready ? Ui.GREEN : Color.WHITE);
            Ui.link(card, ready ? "تجديد الشهادة" : "تسجيل دخول سامسونج", new Runnable() {
                public void run() { if (!installing) samsungSignIn(tv); }
            });
        }
        final File file = picked != null && picked.getName().toLowerCase().endsWith(extension) ? picked : null;
        LinearLayout card = Ui.card(page);
        Ui.text(card, samsung ? "2. الملف" : "الملف", 13, Ui.GREY);
        if (file != null) Ui.text(card, file.getName(), 16, Color.WHITE);
        Ui.link(card, "اختيار ملف " + extension.substring(1).toUpperCase(), new Runnable() {
            public void run() {
                if (installing) return;
                Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE);
                startActivityForResult(intent, 1);
            }
        });
        if (user != null && user.optString("status").equals("active")) {
            Ui.center(page, "باقي لك " + user.optInt("files_left") + " ملفات", 14, Ui.CYAN);
        }
        Button install = Ui.big(page, "تثبيت على " + tv.optString("name"), new Runnable() {
            public void run() { install(samsung, tv, file); }
        });
        Ui.enable(install, file != null && ready && !installing);
        if (!ready) Ui.center(page, "أكمل خطوة الشهادة أولاً", 13, Ui.ORANGE);
        else if (file == null) Ui.center(page, "اختر الملف أولاً", 13, Ui.ORANGE);
        statusView = Ui.text(page, status, 16, statusColor);
        if (!installing && statusColor == Ui.RED && status.length() > 0) Ui.big(page, "عندي مشكلة", new Runnable() {
            public void run() { report((samsung ? "Samsung " : "LG ") + tv.optString("model"), status); }
        });
        if (installing) Ui.link(page, "إلغاء", new Runnable() {
            public void run() { cancel = true; }
        });
        installedList(samsung, tv);
    }

    private void setStatus(String text, int color) {
        status = text;
        statusColor = color;
        if (statusView != null) {
            statusView.setText(text);
            statusView.setTextColor(color);
        }
    }

    private void install(final boolean samsung, final JSONObject tv, final File file) {
        if (installing || file == null) return;
        installing = true;
        cancel = false;
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        setStatus("جارٍ التحقق من الاشتراك…", Color.WHITE);
        installScreen(samsung, tv);
        final Progress progress = new Progress() {
            public void update(final String text) {
                ui.post(new Runnable() {
                    public void run() { if (installing) setStatus(text, Color.WHITE); }
                });
            }
            public boolean cancelled() { return cancel; }
        };
        new Work<JSONObject>() {
            boolean installed;
            JSONObject work() throws Exception {
                // the balance is checked again with the server before every install
                settle();
                JSONObject current = Account.call("app_me", Account.args("p_token", token())).getJSONObject("user");
                if (!Account.allowed(current)) return current;
                if (samsung) {
                    JSONObject saved = identity();
                    if (Certs.repair(saved)) prefs.edit().putString("identity", saved.toString()).commit();
                    Tizen.install(tv.getString("host"), file, Certs.identity(saved, "author"), Certs.identity(saved, "distributor"),
                            android.util.Base64.decode(saved.getString("profile"), android.util.Base64.DEFAULT), progress);
                } else {
                    Lg.install(tv.getString("host"), tv.getString("pem"), tv.getString("pass"), tv.getString("hostKey"),
                            file, progress);
                }
                installed = true;
                Meta meta = Meta.read(file);
                remember(samsung, tv, meta);
                file.delete();
                synchronized (MainActivity.this) {
                    String key = "queue:" + current.optString("id");
                    JSONArray queue = new JSONArray(prefs.getString(key, "[]"));
                    queue.put(new JSONObject().put("app", meta.name).put("brand", samsung ? "Samsung" : "LG"));
                    prefs.edit().putString(key, queue.toString()).commit();
                }
                try {
                    settle();
                    current = Account.call("app_me", Account.args("p_token", token())).getJSONObject("user");
                } catch (Exception ignored) {
                    // the file is taken off the balance the next time the server is reachable
                }
                return current;
            }
            void done(JSONObject current) {
                finishInstall();
                if (installed) {
                    picked = null;
                    justInstalled = true;
                    setStatus("✓ تم التثبيت بنجاح", Ui.GREEN);
                } else {
                    setStatus("", Color.WHITE);
                }
                apply(current, false);
                if (Account.allowed(current)) installScreen(samsung, tv);
            }
            void failed(Exception e) {
                finishInstall();
                setStatus("✕ " + message(e), Ui.RED);
                installScreen(samsung, tv);
            }
        }.run();
    }

    private void finishInstall() {
        installing = false;
        getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
    }

    // MARK: files

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (result == RESULT_OK && data != null && data.getData() != null) load(data.getData());
    }

    /** A file shared to the app from another app */
    private void receive(Intent intent) {
        if (intent == null || !Intent.ACTION_SEND.equals(intent.getAction())) return;
        Uri uri = intent.getParcelableExtra(Intent.EXTRA_STREAM);
        // only files that another app hands over through a content provider
        if (uri != null && "content".equals(uri.getScheme())) load(uri);
    }

    private void load(final Uri uri) {
        if (installing) return;
        new Work<File>() {
            File work() throws Exception {
                String name = "file";
                try (Cursor c = getContentResolver().query(uri, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
                    if (c != null && c.moveToFirst() && c.getString(0) != null) name = new File(c.getString(0)).getName();
                }
                File folder = new File(getCacheDir(), "picked");
                folder.mkdirs();
                File[] old = folder.listFiles();
                if (old != null) for (File f : old) f.delete();
                File copy = new File(folder, name);
                try (InputStream in = getContentResolver().openInputStream(uri); OutputStream out = new FileOutputStream(copy)) {
                    byte[] buffer = new byte[65536];
                    int n;
                    while ((n = in.read(buffer)) > 0) out.write(buffer, 0, n);
                }
                String lower = name.toLowerCase();
                if (lower.endsWith(".wgt")) {
                    Tizen.packageId(copy);
                } else if (lower.endsWith(".ipk")) {
                    byte[] head = new byte[8];
                    try (DataInputStream in = new DataInputStream(new FileInputStream(copy))) {
                        in.readFully(head);
                    }
                    if (!new String(head, "UTF-8").equals("!<arch>\n")) throw new Fail("الملف المختار ليس حزمة IPK صالحة.");
                } else {
                    throw new Fail("اختر ملف IPK (لتلفاز LG) أو WGT (لتلفاز سامسونج).");
                }
                return copy;
            }
            void done(File file) {
                picked = file;
                status = "";
                if (openTv != null) installScreen(tab == 1, openTv);
                else alert("تم استلام " + file.getName() + "، افتح التلفاز واضغط تثبيت.");
            }
        }.run();
    }

    // MARK: Samsung sign in

    private void stopCallback() {
        if (callback != null) {
            try { callback.close(); } catch (IOException ignored) { }
            callback = null;
        }
    }

    private void samsungSignIn(final JSONObject tv) {
        newPage(null, new Runnable() {
            public void run() { installScreen(true, tv); }
        });
        // a web page inside a ScrollView scrolls badly, so this screen has its own layout
        page = Ui.column(this);
        page.setBackgroundColor(0xFF1A1238);
        setContentView(page);
        Ui.link(page, "→ رجوع", new Runnable() {
            public void run() { back.run(); }
        });
        Ui.text(page, "سجّل بالإيميل وكلمة المرور (الدخول بحساب Google لا يعمل هنا).", 14, Ui.ORANGE);
        final String state = UUID.randomUUID().toString().replace("-", "");
        try {
            callback = new ServerSocket();
            callback.setReuseAddress(true);
            callback.bind(new InetSocketAddress("127.0.0.1", Certs.PORT));
        } catch (IOException e) {
            alert("تعذّر بدء تسجيل الدخول: " + e.getMessage());
            return;
        }
        listen(callback, state, tv);
        WebView web = new WebView(this);
        web.getSettings().setJavaScriptEnabled(true);
        web.getSettings().setDomStorageEnabled(true);
        web.setWebViewClient(new WebViewClient());
        page.addView(web, new LinearLayout.LayoutParams(-1, 0, 1));
        web.loadUrl(Certs.signInUrl(state));
    }

    /** Samsung's page posts the token to http://localhost:4794, so this small listener receives it. */
    private void listen(final ServerSocket server, final String state, final JSONObject tv) {
        pool.execute(new Runnable() {
            public void run() {
                while (!server.isClosed()) {
                    try (Socket socket = server.accept()) {
                        socket.setSoTimeout(10000);
                        final Certs.SignIn signIn = Certs.parse(body(socket.getInputStream()), state);
                        socket.getOutputStream().write(("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
                                + "Content-Length: 2\r\nConnection: close\r\n\r\nOK").getBytes("UTF-8"));
                        if (signIn != null) {
                            ui.post(new Runnable() {
                                public void run() { issueCertificate(signIn, tv); }
                            });
                            return;
                        }
                    } catch (IOException ignored) {
                        // closed, or a connection that sent nothing
                    }
                }
            }
        });
    }

    private static String body(InputStream in) throws IOException {
        StringBuilder head = new StringBuilder();
        int c;
        while (head.indexOf("\r\n\r\n") < 0 && head.length() < 20000 && (c = in.read()) >= 0) head.append((char) c);
        int length = 0;
        for (String line : head.toString().toLowerCase().split("\r\n")) {
            if (line.startsWith("content-length:")) length = Integer.parseInt(line.substring(15).trim());
        }
        if (length < 0 || length > 1000000) throw new IOException("bad length");
        byte[] data = new byte[length];
        new DataInputStream(in).readFully(data);
        return new String(data, "UTF-8");
    }

    private void issueCertificate(final Certs.SignIn signIn, final JSONObject tv) {
        newPage("الشهادة", null);
        Ui.text(page, "جارٍ إصدار الشهادة…", 16, Color.WHITE);
        new Work<JSONObject>() {
            JSONObject work() throws Exception {
                List<String> duids = new ArrayList<>();
                JSONArray list = tvs(true);
                for (int i = 0; i < list.length(); i++) duids.add(list.getJSONObject(i).getString("duid"));
                return Certs.issue(signIn, identity(), duids);
            }
            void done(JSONObject identity) {
                prefs.edit().putString("identity", identity.toString()).apply();
                installScreen(true, tv);
            }
            void failed(Exception e) {
                installScreen(true, tv);
                alert(message(e));
            }
        }.run();
    }
}
