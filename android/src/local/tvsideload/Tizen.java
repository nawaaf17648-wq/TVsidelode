package local.tvsideload;

import java.io.*;
import java.security.*;
import java.util.*;
import java.util.regex.*;
import java.util.zip.*;

/** Re-signs a .wgt with the user's Samsung certificate and installs it. */
final class Tizen {
    static final String TOOL_PATH = "/home/owner/share/tmp/sdk_tools";
    private static final String NS = "http://www.w3.org/2000/09/xmldsig#";
    private static final String AUTHOR_PROP = "aXbSAVgmAz0GsBUeZ1UmNDRrxkWhDUVGb45dZcNRq429wX3X+x6kaXT3NdNDTSNVTU+ypkysPMGvQY10fG1EWQ==";
    private static final String DISTRIBUTOR_PROP = "/r5npk2VVA46QFJnejgONBEh4BWtjrtu9x/IFeLksjWyGmB/cMWKSJWQl7aU3YRQRZ3AesG8gF7qGyvKX9Snig==";

    static final class Identity {
        PrivateKey key;
        /** Base64 DER certificates, leaf first */
        List<String> chain;
        Identity(PrivateKey key, List<String> chain) { this.key = key; this.chain = chain; }
    }

    private static final class Item {
        final String name;
        final byte[] data;
        Item(String name, byte[] data) { this.name = name; this.data = data; }
    }

    static String packageId(File wgt) throws Fail {
        Fail bad = new Fail("الملف ليس حزمة WGT صالحة (لا يحتوي config.xml).");
        try (ZipFile zip = new ZipFile(wgt)) {
            ZipEntry entry = zip.getEntry("config.xml");
            if (entry == null) throw bad;
            String text = new String(Net.readAll(zip.getInputStream(entry)), "UTF-8");
            Matcher tag = Pattern.compile("<tizen:application\\s[^>]*>").matcher(text);
            if (!tag.find()) throw bad;
            Matcher id = Pattern.compile("\\spackage\\s*=\\s*[\"']([A-Za-z0-9]{10})[\"']").matcher(tag.group());
            if (!id.find()) throw bad;
            return id.group(1);
        } catch (IOException e) {
            throw bad;
        }
    }

    private static String base64(byte[] data) {
        return android.util.Base64.encodeToString(data, android.util.Base64.NO_WRAP);
    }

    private static String wrap(String text) {
        StringBuilder out = new StringBuilder();
        int i = 0;
        for (; text.length() - i >= 76; i += 76) out.append(text, i, i + 76).append('\n');
        return out.append(text.substring(i)).toString();
    }

    /** Same characters as JavaScript's encodeURIComponent */
    private static String encode(String name) throws IOException {
        StringBuilder out = new StringBuilder();
        for (byte b : name.getBytes("UTF-8")) {
            char c = (char) (b & 255);
            if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || "-_.!~*'()".indexOf(c) >= 0) out.append(c);
            else out.append(String.format(Locale.US, "%%%02X", b & 255));
        }
        return out.toString();
    }

    private static String reference(String uri, String digest) {
        StringBuilder out = new StringBuilder("<Reference URI=\"").append(uri).append("\">\n");
        if (uri.equals("#prop")) out.append("<Transforms>\n<Transform Algorithm=\"http://www.w3.org/2006/12/xml-c14n11\"></Transform>\n</Transforms>\n");
        out.append("<DigestMethod Algorithm=\"http://www.w3.org/2001/04/xmlenc#sha512\"></DigestMethod>\n");
        return out.append("<DigestValue>").append(wrap(digest)).append("</DigestValue>\n</Reference>\n").toString();
    }

    private static Item signature(String id, List<Item> files, Identity identity, String propDigest,
                                  String role, String fileName) throws Exception {
        StringBuilder info = new StringBuilder("<SignedInfo>\n");
        info.append("<CanonicalizationMethod Algorithm=\"http://www.w3.org/2001/10/xml-exc-c14n#\"></CanonicalizationMethod>\n");
        info.append("<SignatureMethod Algorithm=\"http://www.w3.org/2001/04/xmldsig-more#rsa-sha512\"></SignatureMethod>\n");
        MessageDigest sha = MessageDigest.getInstance("SHA-512");
        for (Item file : files) info.append(reference(encode(file.name), base64(sha.digest(file.data))));
        info.append(reference("#prop", propDigest)).append("</SignedInfo>\n");
        String signedInfo = info.toString();

        String canonical = signedInfo.replace("<SignedInfo>", "<SignedInfo xmlns=\"" + NS + "\">");
        canonical = canonical.substring(0, canonical.length() - 1);
        Signature signer = Signature.getInstance("SHA512withRSA");
        signer.initSign(identity.key);
        signer.update(canonical.getBytes("UTF-8"));

        StringBuilder xml = new StringBuilder("<Signature xmlns=\"" + NS + "\" Id=\"" + id + "\">\n");
        xml.append(signedInfo);
        xml.append("<SignatureValue>\n").append(wrap(base64(signer.sign()))).append("\n</SignatureValue>\n");
        xml.append("<KeyInfo>\n<X509Data>");
        for (String certificate : identity.chain) {
            xml.append("\n<X509Certificate>\n").append(wrap(certificate)).append("\n</X509Certificate>");
        }
        xml.append("\n</X509Data>\n</KeyInfo>\n");
        xml.append("<Object Id=\"prop\"><SignatureProperties xmlns:dsp=\"http://www.w3.org/2009/xmldsig-properties\">");
        xml.append("<SignatureProperty Id=\"profile\" Target=\"#" + id + "\"><dsp:Profile URI=\"http://www.w3.org/ns/widgets-digsig#profile\"></dsp:Profile></SignatureProperty>");
        xml.append("<SignatureProperty Id=\"role\" Target=\"#" + id + "\"><dsp:Role URI=\"http://www.w3.org/ns/widgets-digsig#role-" + role + "\"></dsp:Role></SignatureProperty>");
        xml.append("<SignatureProperty Id=\"identifier\" Target=\"#" + id + "\"><dsp:Identifier></dsp:Identifier></SignatureProperty></SignatureProperties></Object>\n");
        xml.append("</Signature>\n");
        return new Item(fileName, xml.toString().getBytes("UTF-8"));
    }

    static byte[] sign(File wgt, Identity author, Identity distributor) throws Exception {
        List<Item> files = new ArrayList<>();
        long total = 0;
        try (ZipFile zip = new ZipFile(wgt)) {
            for (ZipEntry entry : Collections.list(zip.entries())) {
                String name = entry.getName();
                if (entry.isDirectory() || name.matches("(author-signature|signature[0-9]+)\\.xml")) continue;
                total += entry.getSize();
                if (total > 150L * 1024 * 1024) throw new Fail("الحزمة كبيرة جداً.");
                files.add(new Item(name, Net.readAll(zip.getInputStream(entry))));
            }
        }
        Collections.sort(files, new Comparator<Item>() {
            public int compare(Item a, Item b) { return a.name.compareTo(b.name); }
        });
        files.add(0, signature("AuthorSignature", files, author, AUTHOR_PROP, "author", "author-signature.xml"));
        files.add(0, signature("DistributorSignature", files, distributor, DISTRIBUTOR_PROP, "distributor", "signature1.xml"));

        ByteArrayOutputStream out = new ByteArrayOutputStream();
        ZipOutputStream zip = new ZipOutputStream(out);
        for (Item file : files) {
            zip.putNextEntry(new ZipEntry(file.name));
            zip.write(file.data);
            zip.closeEntry();
        }
        zip.close();
        return out.toByteArray();
    }

    private static String match(String pattern, String text, String fallback) {
        Matcher m = Pattern.compile(pattern, Pattern.MULTILINE).matcher(text);
        return m.find() ? m.group(1).trim() : fallback;
    }

    /** {platform version, tool path}; very old TVs have no capability service. */
    private static String[] capability(Sdb sdb) {
        String text = "";
        try { text = sdb.output("capability:", null); } catch (Exception ignored) { }
        String path = match("sdk_toolpath:([^\\r\\n\\x00]*)", text, TOOL_PATH);
        if (!path.matches("/[A-Za-z0-9_./-]+")) path = TOOL_PATH;
        return new String[]{match("platform_version:([0-9.]+)", text, ""), path};
    }

    static String duid(String host) throws Exception {
        try (Sdb sdb = new Sdb(host)) {
            capability(sdb);
            String output = sdb.output("shell:0 getduid", "\n");
            for (String line : output.split("[\\r\\n]+")) {
                if (line.trim().matches("[A-Z0-9]{8,64}")) return line.trim();
            }
            throw new Fail("تعذّر قراءة رقم الجهاز (DUID).");
        }
    }

    static void install(String host, File wgt, Identity author, Identity distributor, byte[] profile,
                        Progress progress) throws Exception {
        progress.update("توقيع الحزمة…");
        String id = packageId(wgt);
        byte[] signed = sign(wgt, author, distributor);
        progress.update("جارٍ الاتصال…");
        try (Sdb sdb = new Sdb(host)) {
            String[] info = capability(sdb);
            // Tizen 4 and older also need the certificate's device profile on the TV
            double version = Double.parseDouble(match("^([0-9]+(\\.[0-9]+)?)", info[0], "99"));
            if (version <= 4.0) {
                sdb.push(profile, (version < 3.0 ? "/home/developer" : info[1]) + "/device-profile.xml", null);
            }
            sdb.timeout(60);
            String remote = info[1] + "/sideload.wgt";
            sdb.push(signed, remote, progress);
            progress.update("التثبيت على التلفاز…");
            sdb.timeout(240);
            String output = sdb.output("shell:0 vd_appinstall " + id + " " + remote, "spend time");
            try { sdb.output("shell:0 rmfile " + remote, null); } catch (Exception ignored) { }
            check(output);
        }
    }

    private static void check(String output) throws Fail {
        String lower = output.toLowerCase();
        if (lower.contains("install completed")) return;
        List<String> lines = Arrays.asList(output.trim().split("[\\r\\n]+"));
        StringBuilder reply = new StringBuilder();
        for (String line : lines.subList(Math.max(0, lines.size() - 6), lines.size())) reply.append(line).append('\n');
        String start = lower.contains("certificate") || lower.contains("signature")
                ? "التلفاز رفض الشهادة. إن كان التطبيق مثبتاً من قبل فاحذفه من التلفاز وأعد المحاولة."
                : "فشل التثبيت.";
        throw new Fail(start + "\nرد التلفاز:\n" + reply);
    }
}
