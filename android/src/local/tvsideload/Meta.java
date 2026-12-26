package local.tvsideload;

import java.io.*;
import java.util.*;
import java.util.regex.*;
import java.util.zip.*;

/** Name and icon of an .ipk or .wgt, for the list of installed apps. Best effort: never fails. */
final class Meta {
    String id, name;
    byte[] icon;

    private static final int LIMIT = 2 * 1024 * 1024;

    static Meta read(File file) {
        Meta meta = new Meta();
        meta.name = file.getName().replaceFirst("\\.[^.]+$", "");
        meta.id = meta.name;
        try {
            if (file.getName().toLowerCase().endsWith(".wgt")) wgt(file, meta);
            else ipk(file, meta);
        } catch (Exception ignored) {
        }
        return meta;
    }

    private static String find(String pattern, String text) {
        Matcher m = Pattern.compile(pattern, Pattern.DOTALL).matcher(text);
        return m.find() ? m.group(1).trim() : null;
    }

    private static byte[] read(InputStream in, long max) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buffer = new byte[16384];
        int n;
        while (out.size() < max && (n = in.read(buffer, 0, (int) Math.min(buffer.length, max - out.size()))) > 0) {
            out.write(buffer, 0, n);
        }
        return out.toByteArray();
    }

    private static void wgt(File file, Meta meta) throws IOException {
        try (ZipFile zip = new ZipFile(file)) {
            ZipEntry config = zip.getEntry("config.xml");
            if (config == null) return;
            String text = new String(read(zip.getInputStream(config), LIMIT), "UTF-8");
            String id = find("<tizen:application\\s[^>]*\\bid=\"([^\"]+)\"", text);
            String name = find("<name(?:\\s[^>]*)?>([^<]+)</name>", text);
            String icon = find("<icon\\s[^>]*\\bsrc=\"([^\"]+)\"", text);
            if (id != null) meta.id = id;
            if (name != null) meta.name = name.replace("&amp;", "&");
            if (icon != null) {
                ZipEntry entry = zip.getEntry(icon);
                if (entry != null && entry.getSize() <= LIMIT) meta.icon = read(zip.getInputStream(entry), LIMIT);
            }
        }
    }

    /** A decompressed stream of the data.tar.gz member of the ar archive. */
    private static InputStream data(File file) throws IOException {
        DataInputStream in = new DataInputStream(new BufferedInputStream(new FileInputStream(file)));
        byte[] magic = new byte[8], header = new byte[60];
        in.readFully(magic);
        while (true) {
            in.readFully(header);
            String name = new String(header, 0, 16, "UTF-8").trim();
            long size = Long.parseLong(new String(header, 48, 10, "UTF-8").trim());
            if (name.startsWith("data.tar.gz")) return new GZIPInputStream(in, 65536);
            skip(in, size + (size & 1));
        }
    }

    private static void skip(DataInputStream in, long count) throws IOException {
        byte[] buffer = new byte[16384];
        while (count > 0) {
            int n = (int) Math.min(buffer.length, count);
            in.readFully(buffer, 0, n);
            count -= n;
        }
    }

    private interface Visitor {
        boolean wants(String name);
        /** Returns true to stop. */
        boolean file(String name, byte[] data);
    }

    private static void walk(File file, Visitor visitor) throws IOException {
        try (DataInputStream in = new DataInputStream(data(file))) {
            byte[] header = new byte[512];
            String longName = null;
            while (true) {
                in.readFully(header);
                if (header[0] == 0) return;
                String name = text(header, 0, 100);
                String prefix = text(header, 345, 155);
                if (text(header, 257, 6).startsWith("ustar") && !prefix.isEmpty()) name = prefix + "/" + name;
                long size = Long.parseLong("0" + text(header, 124, 12).trim(), 8);
                long padded = (size + 511) / 512 * 512;
                char type = (char) header[156];
                if (type == 'L' && size <= 4096) {
                    byte[] raw = new byte[(int) padded];
                    in.readFully(raw);
                    longName = text(raw, 0, (int) size);
                    continue;
                }
                if (longName != null) name = longName;
                longName = null;
                if (name.startsWith("./")) name = name.substring(2);
                if ((type == '0' || type == 0) && size <= LIMIT && visitor.wants(name)) {
                    byte[] raw = new byte[(int) padded];
                    in.readFully(raw);
                    if (visitor.file(name, Arrays.copyOf(raw, (int) size))) return;
                } else {
                    skip(in, padded);
                }
            }
        }
    }

    private static String text(byte[] bytes, int from, int length) throws IOException {
        int end = from;
        while (end < from + length && bytes[end] != 0) end++;
        return new String(bytes, from, end - from, "UTF-8");
    }

    private static void ipk(File file, final Meta meta) throws IOException {
        final String[] found = new String[2];
        walk(file, new Visitor() {
            public boolean wants(String name) {
                return name.contains("applications/") && name.endsWith("/appinfo.json");
            }
            public boolean file(String name, byte[] data) {
                found[0] = name.substring(0, name.lastIndexOf('/') + 1);
                try { found[1] = new String(data, "UTF-8"); } catch (UnsupportedEncodingException ignored) { }
                return true;
            }
        });
        if (found[1] == null) return;
        String id = find("\"id\"\\s*:\\s*\"([^\"]+)\"", found[1]);
        String title = find("\"title\"\\s*:\\s*\"([^\"]+)\"", found[1]);
        String icon = find("\"largeIcon\"\\s*:\\s*\"([^\"]+)\"", found[1]);
        if (icon == null) icon = find("\"icon\"\\s*:\\s*\"([^\"]+)\"", found[1]);
        if (id != null) meta.id = id;
        if (title != null) meta.name = title;
        if (icon == null) return;
        final String wanted = found[0] + icon.replace("\\/", "/").replaceFirst("^\\./", "");
        walk(file, new Visitor() {
            public boolean wants(String name) { return name.equals(wanted); }
            public boolean file(String name, byte[] data) {
                meta.icon = data;
                return true;
            }
        });
    }
}
