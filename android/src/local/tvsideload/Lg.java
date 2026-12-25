package local.tvsideload;

import com.jcraft.jsch.*;
import org.json.*;
import java.io.*;
import java.util.UUID;

/** LG webOS Developer Mode: SSH on port 9922 with the TV's own key. */
final class Lg {
    static final String TEMP = "/media/developer/temp";

    /** Remembers the TV's host key and refuses a different one before logging in. */
    private static final class Pin implements HostKeyRepository {
        final String expected;
        String seen;
        Pin(String expected) { this.expected = expected; }
        public int check(String host, byte[] key) {
            seen = android.util.Base64.encodeToString(key, android.util.Base64.NO_WRAP);
            return expected == null || expected.equals(seen) ? OK : CHANGED;
        }
        public void add(HostKey hostkey, UserInfo ui) { }
        public void remove(String host, String type) { }
        public void remove(String host, String type, byte[] key) { }
        public String getKnownHostsRepositoryID() { return "pin"; }
        public HostKey[] getHostKey() { return new HostKey[0]; }
        public HostKey[] getHostKey(String host, String type) { return new HostKey[0]; }
    }

    static String downloadKey(String host) throws Fail {
        try {
            String pem = new String(Net.http("http://" + host + ":9991/webos_rsa", null, null, null, 10000), "UTF-8");
            if (pem.contains("PRIVATE KEY")) return pem;
        } catch (IOException ignored) {
        } catch (Fail ignored) {
        }
        throw new Fail("تعذّر تحميل المفتاح. افتح تطبيق Developer Mode على التلفاز وفعّل Key Server.");
    }

    static final class Connection {
        final Session session;
        final String hostKey;
        Connection(Session session, String hostKey) { this.session = session; this.hostKey = hostKey; }
    }

    static Connection connect(String host, String pem, String passphrase, String pinned) throws Fail {
        Pin pin = new Pin(pinned);
        try {
            JSch jsch = new JSch();
            jsch.addIdentity("tv", pem.getBytes("UTF-8"), null, passphrase.getBytes("UTF-8"));
            jsch.setHostKeyRepository(pin);
            Session session = jsch.getSession("prisoner", host, 9922);
            session.setConfig("StrictHostKeyChecking", "yes");
            session.setConfig("PreferredAuthentications", "publickey");
            session.connect(15000);
            return new Connection(session, pin.seen);
        } catch (UnsupportedEncodingException e) {
            throw new Fail(e.toString());
        } catch (JSchException e) {
            if (pinned != null && pin.seen != null && !pinned.equals(pin.seen)) {
                throw new Fail("بصمة التلفاز تغيّرت. إن أعدت ضبطه فاحذفه من القائمة وأضفه من جديد. وإلا فلا تتصل.");
            }
            if (String.valueOf(e.getMessage()).toLowerCase().contains("auth")) {
                throw new Fail("رُفض الدخول. تحقق من رمز المرور (حساس لحالة الأحرف).");
            }
            throw new Fail("تعذّر الاتصال بالتلفاز. تأكد أنه يعمل وعلى نفس الشبكة وأن Developer Mode مفعّل.\n" + e.getMessage());
        }
    }

    private static String run(Session session, String command) throws Exception {
        ChannelExec channel = (ChannelExec) session.openChannel("exec");
        channel.setCommand(command);
        InputStream in = channel.getInputStream();
        channel.connect(15000);
        String output = new String(Net.readAll(in), "UTF-8");
        for (int i = 0; i < 100 && !channel.isClosed(); i++) Thread.sleep(100);
        int status = channel.getExitStatus();
        channel.disconnect();
        if (status != 0) throw new Fail("فشل أمر على التلفاز (" + status + ")");
        return output;
    }

    static void install(String host, String pem, String passphrase, String pinned, File ipk, Progress progress) throws Exception {
        progress.update("جارٍ الاتصال…");
        Session session = connect(host, pem, passphrase, pinned).session;
        // generated name: user-controlled file names never reach the TV shell
        String remote = TEMP + "/sideload-" + UUID.randomUUID() + ".ipk";
        try {
            run(session, "mkdir -p '" + TEMP + "'");
            ChannelExec upload = (ChannelExec) session.openChannel("exec");
            upload.setCommand("cat > '" + remote + "'");
            OutputStream out = upload.getOutputStream();
            upload.connect(15000);
            InputStream file = new FileInputStream(ipk);
            byte[] buffer = new byte[16384];
            long sent = 0;
            int n, last = -1;
            try {
                while ((n = file.read(buffer)) > 0) {
                    if (progress.cancelled()) throw new Fail("أُلغيت العملية.");
                    out.write(buffer, 0, n);
                    out.flush();
                    sent += n;
                    int percent = (int) (sent * 100 / Math.max(1, ipk.length()));
                    if (percent != last) progress.update("جارٍ النقل " + percent + "%");
                    last = percent;
                }
            } finally {
                file.close();
            }
            out.close();
            for (int i = 0; i < 600 && !upload.isClosed(); i++) Thread.sleep(100);
            upload.disconnect();
            if (!run(session, "wc -c < '" + remote + "'").trim().equals(String.valueOf(ipk.length()))) {
                throw new Fail("حجم الملف على التلفاز لا يطابق الأصل (قد تكون المساحة ممتلئة).");
            }

            progress.update("جارٍ التثبيت…");
            ChannelExec install = (ChannelExec) session.openChannel("exec");
            install.setCommand("/usr/bin/luna-send-pub -i luna://com.webos.appInstallService/dev/install "
                    + "'{\"id\":\"com.ares.defaultName\",\"ipkUrl\":\"" + remote + "\",\"subscribe\":true}'");
            InputStream in = install.getInputStream();
            install.connect(15000);
            waitForResult(install, in, progress);
        } finally {
            // luna-send -i never exits, so the whole connection is dropped
            try { if (session.isConnected()) run(session, "rm -f '" + remote + "'"); } catch (Exception ignored) { }
            session.disconnect();
        }
    }

    private static void waitForResult(ChannelExec channel, InputStream in, Progress progress) throws Exception {
        long deadline = System.currentTimeMillis() + 300000;
        StringBuilder pending = new StringBuilder();
        byte[] buffer = new byte[4096];
        while (System.currentTimeMillis() < deadline) {
            if (in.available() > 0) {
                int n = in.read(buffer);
                if (n < 0) break;
                pending.append(new String(buffer, 0, n, "UTF-8"));
                int end;
                while ((end = objectEnd(pending)) > 0) {
                    JSONObject reply = new JSONObject(pending.substring(0, end));
                    pending.delete(0, end);
                    if (!reply.optBoolean("returnValue", true)) {
                        throw new Fail("رفض التلفاز التثبيت: " + reply.optString("errorText", reply.optString("errorMessage")));
                    }
                    JSONObject details = reply.optJSONObject("details");
                    if (details == null || !details.has("state")) continue;
                    String state = details.getString("state"), lower = state.toLowerCase();
                    if (lower.contains("failed")) throw new Fail("رفض التلفاز التثبيت: " + details.optString("reason", state));
                    if (lower.startsWith("installed") || lower.startsWith("success")) return;
                    progress.update("جارٍ التثبيت: " + state);
                }
            } else if (channel.isClosed()) {
                break;
            } else {
                Thread.sleep(100);
            }
        }
        throw new Fail("انتهى الاتصال أو المهلة قبل تأكيد النتيجة.");
    }

    /** Index after the first complete JSON object, or -1. */
    private static int objectEnd(CharSequence text) {
        int depth = 0;
        boolean quoted = false, escaped = false;
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            if (quoted) {
                if (escaped) escaped = false;
                else if (c == '\\') escaped = true;
                else if (c == '"') quoted = false;
            } else if (c == '"') quoted = true;
            else if (c == '{') depth++;
            else if (c == '}' && --depth == 0) return i + 1;
        }
        return -1;
    }
}
