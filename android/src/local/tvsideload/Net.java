package local.tvsideload;

import java.io.*;
import java.net.*;
import java.util.*;
import java.util.concurrent.*;

final class Net {
    static byte[] readAll(InputStream in) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buffer = new byte[16384];
        int n;
        while ((n = in.read(buffer)) > 0) out.write(buffer, 0, n);
        in.close();
        return out.toByteArray();
    }

    /** GET when body is null, POST otherwise. Fails on any status but 200. */
    static byte[] http(String url, byte[] body, String contentType, String apiKey, int timeout) throws IOException, Fail {
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
        c.setConnectTimeout(timeout);
        c.setReadTimeout(timeout);
        if (apiKey != null) c.setRequestProperty("apikey", apiKey);
        if (body != null) {
            c.setDoOutput(true);
            c.setRequestMethod("POST");
            c.setRequestProperty("Content-Type", contentType);
            OutputStream out = c.getOutputStream();
            out.write(body);
            out.close();
        }
        int status = c.getResponseCode();
        if (status != 200) {
            String detail = "";
            if (c.getErrorStream() != null) detail = new String(readAll(c.getErrorStream()), "UTF-8");
            throw new Fail("الخادم رفض الطلب (" + status + ") " + detail.substring(0, Math.min(200, detail.length())));
        }
        return readAll(c.getInputStream());
    }

    static String wifiAddress() {
        try {
            String other = null;
            for (NetworkInterface face : Collections.list(NetworkInterface.getNetworkInterfaces())) {
                for (InetAddress a : Collections.list(face.getInetAddresses())) {
                    if (!(a instanceof Inet4Address) || !a.isSiteLocalAddress()) continue;
                    if (face.getName().startsWith("wlan")) return a.getHostAddress();
                    if (!face.getName().startsWith("rmnet") && !face.getName().startsWith("tun")) other = a.getHostAddress();
                }
            }
            return other;
        } catch (SocketException e) {
            return null;
        }
    }

    /** Addresses on the phone's /24 network with this port open. */
    static List<String> scan(final int port) throws InterruptedException {
        final List<String> found = Collections.synchronizedList(new ArrayList<String>());
        String own = wifiAddress();
        if (own == null) return found;
        final String prefix = own.substring(0, own.lastIndexOf('.') + 1);
        ExecutorService pool = Executors.newFixedThreadPool(32);
        for (int i = 1; i < 255; i++) {
            final String host = prefix + i;
            pool.execute(new Runnable() {
                public void run() {
                    Socket s = new Socket();
                    try {
                        s.connect(new InetSocketAddress(host, port), 700);
                        found.add(host);
                    } catch (IOException ignored) {
                    } finally {
                        try { s.close(); } catch (IOException ignored) { }
                    }
                }
            });
        }
        pool.shutdown();
        pool.awaitTermination(30, TimeUnit.SECONDS);
        return found;
    }
}
