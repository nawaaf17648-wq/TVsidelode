package local.tvsideload;

import org.json.*;
import java.io.*;
import java.net.*;
import java.security.*;
import java.security.cert.CertificateFactory;
import java.security.spec.PKCS8EncodedKeySpec;
import java.util.*;
import java.util.zip.*;

/** Samsung's certificate service, the same one Tizen Studio's Certificate Manager uses. */
final class Certs {
    private static final String BASE = "https://svdca.samsungqbe.com/apis/";
    private static final String EXTENSION_INFO = "https://download.tizen.org/sdk/tizenstudio/official/extension_info.xml";
    private static final String FALLBACK_EXTENSION = "https://download.tizen.org/sdk/extensions/tizen-certificate-extension_2.0.75.zip";
    private static final String AUTHOR_CA = "vd_tizen_dev_author_ca.cer";
    private static final String DISTRIBUTOR_CA = "vd_tizen_dev_public2.crt";
    static final int PORT = 4794;

    // MARK: sign in

    static final class SignIn {
        String token, userId, email;
    }

    static String signInUrl(String state) {
        return "https://account.samsung.com/accounts/be1dce529476c1a6d407c4c7578c31bd/signInGate?locale=&clientId=v285zxnl3h"
                + "&redirect_uri=http%3A%2F%2Flocalhost%3A" + PORT + "%2Fsignin%2Fcallback&state=" + state + "&tokenType=TOKEN";
    }

    /** Form body "state=…&code=<percent-encoded JSON>" */
    static SignIn parse(String body, String state) {
        Map<String, String> fields = new HashMap<>();
        for (String part : body.split("&")) {
            int split = part.indexOf('=');
            if (split < 0) continue;
            try {
                fields.put(part.substring(0, split), URLDecoder.decode(part.substring(split + 1).replace("+", "%2B"), "UTF-8"));
            } catch (Exception ignored) { }
        }
        if (!state.equals(fields.get("state")) || !fields.containsKey("code")) return null;
        try {
            JSONObject json = new JSONObject(fields.get("code"));
            SignIn result = new SignIn();
            result.token = json.getString("access_token");
            result.userId = json.getString("userId");
            result.email = json.optString("inputEmailID", "user@example.com");
            return result;
        } catch (JSONException e) {
            return null;
        }
    }

    // MARK: certificate signing request (DER)

    private static byte[] join(byte[]... parts) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        for (byte[] p : parts) out.write(p, 0, p.length);
        return out.toByteArray();
    }

    private static byte[] node(int tag, byte[] content) {
        int n = content.length;
        byte[] head = n < 128 ? new byte[]{(byte) tag, (byte) n}
                : n < 256 ? new byte[]{(byte) tag, (byte) 0x81, (byte) n}
                : new byte[]{(byte) tag, (byte) 0x82, (byte) (n >> 8), (byte) n};
        return join(head, content);
    }

    private static byte[] seq(byte[]... parts) { return node(0x30, join(parts)); }

    private static byte[] oid(int... values) {
        byte[] bytes = new byte[values.length];
        for (int i = 0; i < values.length; i++) bytes[i] = (byte) values[i];
        return node(0x06, bytes);
    }

    static String csr(String commonName, String email, List<String> uris, KeyPair pair) throws Exception {
        byte[] name = node(0x31, seq(oid(0x55, 0x04, 0x03), node(0x0c, commonName.getBytes("UTF-8"))));
        if (email != null) {
            name = join(name, node(0x31, seq(oid(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x01),
                    node(0x16, email.getBytes("UTF-8")))));
        }
        byte[] attributes = new byte[0];
        if (!uris.isEmpty()) {
            byte[] names = new byte[0];
            for (String uri : uris) names = join(names, node(0x86, uri.getBytes("UTF-8")));
            byte[] altName = seq(oid(0x55, 0x1d, 0x11), node(0x04, seq(names)));
            attributes = seq(oid(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x0e), node(0x31, seq(altName)));
        }
        // getEncoded() of an RSA public key already is the SubjectPublicKeyInfo structure
        byte[] info = seq(node(0x02, new byte[]{0}), seq(name), pair.getPublic().getEncoded(), node(0xa0, attributes));
        Signature signer = Signature.getInstance("SHA512withRSA");
        signer.initSign(pair.getPrivate());
        signer.update(info);
        byte[] request = seq(info, seq(oid(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0d), node(0x05, new byte[0])),
                node(0x03, join(new byte[]{0}, signer.sign())));
        return "-----BEGIN CERTIFICATE REQUEST-----\n"
                + android.util.Base64.encodeToString(request, android.util.Base64.DEFAULT)
                + "-----END CERTIFICATE REQUEST-----\n";
    }

    // MARK: service

    private static String certificate(byte[] data) throws Exception {
        String text = new String(data, "UTF-8");
        int begin = text.indexOf("-----BEGIN CERTIFICATE-----");
        int end = text.indexOf("-----END CERTIFICATE-----");
        if (begin >= 0 && end > begin) return text.substring(begin + 27, end).replaceAll("\\s", "");
        if (data.length == 0 || data[0] != 0x30) throw new Fail("رد غير متوقع من خدمة شهادات سامسونج.");
        return android.util.Base64.encodeToString(data, android.util.Base64.NO_WRAP);
    }

    private static Map<String, byte[]> unzip(byte[] archive, String... suffixes) throws IOException {
        Map<String, byte[]> found = new LinkedHashMap<>();
        ZipInputStream zip = new ZipInputStream(new ByteArrayInputStream(archive));
        ZipEntry entry;
        while ((entry = zip.getNextEntry()) != null) {
            for (String suffix : suffixes) {
                if (!entry.getName().endsWith(suffix)) continue;
                ByteArrayOutputStream out = new ByteArrayOutputStream();
                byte[] buffer = new byte[16384];
                int n;
                while ((n = zip.read(buffer)) > 0) out.write(buffer, 0, n);
                found.put(entry.getName(), out.toByteArray());
            }
        }
        zip.close();
        return found;
    }

    /** The extension Samsung publishes now. Its authorities change, so the version is not fixed here. */
    private static String currentExtension() {
        try {
            String info = new String(Net.http(EXTENSION_INFO, null, null, null, 30000), "UTF-8");
            for (String block : info.split("</extension>")) {
                if (!block.contains("Samsung Certificate Extension")) continue;
                int open = block.indexOf("<repository>"), close = block.indexOf("</repository>");
                if (open < 0 || close < open) continue;
                String url = block.substring(open + 12, close).trim();
                if (url.startsWith("https://download.tizen.org/")) return url;
            }
        } catch (Exception ignored) { }
        return FALLBACK_EXTENSION;
    }

    /** Whether the leaf really was signed by the authority. A mismatch is the TV's "Invalid certificate chain". */
    static boolean signedBy(String leaf, String authority) {
        try {
            CertificateFactory factory = CertificateFactory.getInstance("X.509");
            java.security.cert.Certificate child = factory.generateCertificate(
                    new ByteArrayInputStream(android.util.Base64.decode(leaf, android.util.Base64.DEFAULT)));
            java.security.cert.Certificate parent = factory.generateCertificate(
                    new ByteArrayInputStream(android.util.Base64.decode(authority, android.util.Base64.DEFAULT)));
            child.verify(parent.getPublicKey());
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    /** The leaf followed by the authority that signed it: the newest one, or else the saved one. */
    private static JSONArray matched(String leaf, String latest, String saved) throws Exception {
        if (signedBy(leaf, latest)) return new JSONArray().put(leaf).put(latest);
        if (saved != null && signedBy(leaf, saved)) return new JSONArray().put(leaf).put(saved);
        throw new Fail("شهادة سامسونج لا تطابق الشهادة الوسيطة. أرسل هذه الرسالة للمطوّر.");
    }

    /**
     * Certificates saved by older versions can carry an outdated authority. It is replaced here,
     * keeping the same keys, so no new sign-in is needed. Returns true if anything changed.
     */
    static boolean repair(JSONObject identity) throws Exception {
        JSONArray author = identity.getJSONArray("authorChain"), distributor = identity.getJSONArray("distributorChain");
        if (signedBy(author.getString(0), author.getString(1))
                && signedBy(distributor.getString(0), distributor.getString(1))) return false;
        String[] cas = downloadCAs();
        identity.put("authorChain", matched(author.getString(0), cas[0], author.getString(1)));
        identity.put("distributorChain", matched(distributor.getString(0), cas[1], distributor.getString(1)));
        return true;
    }

    /** The public intermediate certificates (zip in zip in jar). Returns {author, distributor}. */
    private static String[] downloadCAs() throws Exception {
        byte[] outer = Net.http(currentExtension(), null, null, null, 60000);
        String author = null, distributor = null;
        for (byte[] middle : unzip(outer, ".zip").values()) {
            for (byte[] jar : unzip(middle, ".jar").values()) {
                for (Map.Entry<String, byte[]> e : unzip(jar, AUTHOR_CA, DISTRIBUTOR_CA).entrySet()) {
                    if (e.getKey().endsWith(AUTHOR_CA)) author = certificate(e.getValue());
                    else distributor = certificate(e.getValue());
                }
            }
        }
        if (author == null || distributor == null) throw new Fail("تعذّر استخراج شهادات سامسونج.");
        return new String[]{author, distributor};
    }

    private static byte[] post(String path, SignIn signIn, String csr, boolean distributor) throws Exception {
        String boundary = "tvsideload-" + UUID.randomUUID();
        Map<String, String> fields = new LinkedHashMap<>();
        fields.put("access_token", signIn.token);
        fields.put("user_id", signIn.userId);
        fields.put("platform", "VD");
        if (distributor) {
            fields.put("privilege_level", "public");
            fields.put("developer_type", "Individual");
        }
        StringBuilder body = new StringBuilder();
        for (Map.Entry<String, String> f : fields.entrySet()) {
            body.append("--").append(boundary).append("\r\nContent-Disposition: form-data; name=\"")
                    .append(f.getKey()).append("\"\r\n\r\n").append(f.getValue()).append("\r\n");
        }
        body.append("--").append(boundary).append("\r\nContent-Disposition: form-data; name=\"csr\"; filename=\"")
                .append(distributor ? "distributor.csr" : "author.csr")
                .append("\"\r\nContent-Type: application/octet-stream\r\n\r\n").append(csr)
                .append("\r\n--").append(boundary).append("--\r\n");
        return Net.http(BASE + path, body.toString().getBytes("UTF-8"), "multipart/form-data; boundary=" + boundary, null, 60000);
    }

    private static KeyPair newKey() throws Exception {
        KeyPairGenerator generator = KeyPairGenerator.getInstance("RSA");
        generator.initialize(2048);
        return generator.generateKeyPair();
    }

    private static String encode(byte[] data) {
        return android.util.Base64.encodeToString(data, android.util.Base64.NO_WRAP);
    }

    static Tizen.Identity identity(JSONObject saved, String who) throws Exception {
        byte[] der = android.util.Base64.decode(saved.getString(who + "Key"), android.util.Base64.DEFAULT);
        PrivateKey key = KeyFactory.getInstance("RSA").generatePrivate(new PKCS8EncodedKeySpec(der));
        JSONArray chain = saved.getJSONArray(who + "Chain");
        List<String> list = new ArrayList<>();
        for (int i = 0; i < chain.length(); i++) list.add(chain.getString(i));
        return new Tizen.Identity(key, list);
    }

    /**
     * Certificates covering these TVs plus those of the previous identity.
     * The author key is kept, otherwise installed apps could no longer be updated.
     */
    static JSONObject issue(SignIn signIn, JSONObject previous, List<String> duids) throws Exception {
        String[] cas = downloadCAs();
        JSONObject result = new JSONObject();
        TreeSet<String> all = new TreeSet<>(duids);
        if (previous != null) {
            result.put("authorKey", previous.getString("authorKey"));
            JSONArray chain = previous.getJSONArray("authorChain");
            result.put("authorChain", matched(chain.getString(0), cas[0], chain.getString(1)));
            JSONArray old = previous.getJSONArray("duids");
            for (int i = 0; i < old.length(); i++) all.add(old.getString(i));
        } else {
            KeyPair author = newKey();
            String certificate = certificate(post("v3/authors", signIn,
                    csr("TVSideload", null, new ArrayList<String>(), author), false));
            result.put("authorKey", encode(author.getPrivate().getEncoded()));
            result.put("authorChain", matched(certificate, cas[0], null));
        }
        List<String> uris = new ArrayList<>();
        uris.add("URN:tizen:packageid=");
        for (String duid : all) uris.add("URN:tizen:deviceid=" + duid);
        KeyPair distributor = newKey();
        String request = csr("TizenSDK", signIn.email, uris, distributor);
        byte[] profile = post("v1/distributors", signIn, request, true);
        String certificate = certificate(post("v3/distributors", signIn, request, true));
        result.put("distributorKey", encode(distributor.getPrivate().getEncoded()));
        result.put("distributorChain", matched(certificate, cas[1], null));
        result.put("profile", encode(profile));
        result.put("duids", new JSONArray(all));
        return result;
    }
}
