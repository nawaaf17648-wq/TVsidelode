package local.tvsideload;

import java.io.*;
import java.net.*;
import java.nio.*;
import java.util.*;

/** Samsung's "sdb" (an ADB dialect) spoken directly to the TV. One stream at a time, one thread. */
final class Sdb implements Closeable {
    private static final int CNXN = 0x4e584e43, OPEN = 0x4e45504f, OKAY = 0x59414b4f,
            CLSE = 0x45534c43, WRTE = 0x45545257, AUTH = 0x48545541;

    private static final class Packet {
        int command, arg0, arg1;
        byte[] data;
    }

    private final Socket socket = new Socket();
    private InputStream in;
    private OutputStream out;
    private int maxPayload = 4096, nextId = 1, localId, remoteId;
    private final LinkedList<byte[]> inbox = new LinkedList<>();
    private boolean closedByPeer;

    Sdb(String host) throws Fail {
        try {
            socket.connect(new InetSocketAddress(host, 26101), 8000);
            socket.setSoTimeout(15000);
            in = new BufferedInputStream(socket.getInputStream());
            out = socket.getOutputStream();
        } catch (IOException e) {
            close();
            throw new Fail("تعذّر الاتصال بالتلفاز. تأكد أن Developer mode مفعّل، وأن Host PC IP هو عنوان جوالك، ثم أعد تشغيل التلفاز بالضغط المطول على زر التشغيل.");
        }
        try {
            send(CNXN, 0x01000000, 65536, "host::\0".getBytes("UTF-8"), 7);
            Packet reply = receive();
            if (reply.command == AUTH) throw new Fail("التلفاز يطلب مصادقة غير مدعومة.");
            if (reply.command != CNXN) throw new Fail("رد غير متوقع من التلفاز.");
            maxPayload = Math.max(1024, Math.min(reply.arg1, 65536));
        } catch (IOException e) {
            close();
            throw new Fail("التلفاز رفض الاتصال. تأكد أن Host PC IP في Developer mode هو عنوان جوالك الحالي ثم أعد تشغيل التلفاز.");
        }
    }

    public void close() {
        try { socket.close(); } catch (IOException ignored) { }
    }

    void timeout(int seconds) throws IOException {
        socket.setSoTimeout(seconds * 1000);
    }

    private void send(int command, int arg0, int arg1, byte[] data, int length) throws IOException {
        int checksum = 0;
        for (int i = 0; i < length; i++) checksum += data[i] & 255;
        ByteBuffer packet = ByteBuffer.allocate(24 + length).order(ByteOrder.LITTLE_ENDIAN);
        packet.putInt(command).putInt(arg0).putInt(arg1).putInt(length).putInt(checksum).putInt(~command);
        packet.put(data, 0, length);
        out.write(packet.array());
        out.flush();
    }

    private void send(int command, int arg0, int arg1) throws IOException {
        send(command, arg0, arg1, new byte[0], 0);
    }

    private byte[] exactly(int count) throws IOException {
        byte[] buffer = new byte[count];
        new DataInputStream(in).readFully(buffer);
        return buffer;
    }

    private Packet receive() throws IOException {
        ByteBuffer header = ByteBuffer.wrap(exactly(24)).order(ByteOrder.LITTLE_ENDIAN);
        Packet p = new Packet();
        p.command = header.getInt();
        p.arg0 = header.getInt();
        p.arg1 = header.getInt();
        int length = header.getInt();
        if (length < 0 || length > 1 << 20) throw new IOException("bad packet");
        p.data = exactly(length);
        return p;
    }

    /** Handles one packet for the current stream. Returns true when it was an acknowledgement. */
    private boolean pump() throws IOException {
        Packet p = receive();
        if (p.arg1 != localId) {
            if (p.command == WRTE) send(CLSE, 0, p.arg0);
            return false;
        }
        if (p.command == OKAY) {
            remoteId = p.arg0;
            return true;
        }
        if (p.command == WRTE) {
            send(OKAY, localId, p.arg0);
            inbox.add(p.data);
        } else if (p.command == CLSE) {
            closedByPeer = true;
        }
        return false;
    }

    private void open(String service) throws IOException, Fail {
        localId = nextId++;
        remoteId = 0;
        inbox.clear();
        closedByPeer = false;
        byte[] name = (service + "\0").getBytes("UTF-8");
        send(OPEN, localId, 0, name, name.length);
        while (remoteId == 0) {
            pump();
            if (closedByPeer) throw new Fail("رفض التلفاز الخدمة: " + service.substring(0, Math.min(30, service.length())));
        }
    }

    private byte[] read() throws IOException {
        while (inbox.isEmpty()) {
            if (closedByPeer) return null;
            pump();
        }
        return inbox.removeFirst();
    }

    private void write(byte[] data, int length) throws IOException {
        send(WRTE, localId, remoteId, data, length);
        while (!pump()) {
            if (closedByPeer) throw new IOException("closed");
        }
    }

    private void finish() throws IOException {
        if (!closedByPeer) send(CLSE, localId, remoteId);
    }

    /** Runs a service and returns its output, stopping early once it contains stopAt (lower case). */
    String output(String service, String stopAt) throws IOException, Fail {
        open(service);
        ByteArrayOutputStream collected = new ByteArrayOutputStream();
        byte[] chunk;
        while ((chunk = read()) != null) {
            collected.write(chunk);
            if (stopAt != null && collected.toString("UTF-8").toLowerCase().contains(stopAt)) break;
        }
        finish();
        return collected.toString("UTF-8");
    }

    private static byte[] header(String id, int value) throws IOException {
        ByteBuffer b = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN);
        b.put(id.getBytes("UTF-8")).putInt(value);
        return b.array();
    }

    /** The "sync:" file transfer of ADB. */
    void push(byte[] data, String path, Progress progress) throws IOException, Fail {
        open("sync:");
        byte[] target = (path + ",33188").getBytes("UTF-8");
        ByteArrayOutputStream pending = new ByteArrayOutputStream();
        pending.write(header("SEND", target.length));
        pending.write(target);
        int offset = 0, last = -1;
        while (offset < data.length) {
            if (progress != null && progress.cancelled()) throw new Fail("أُلغيت العملية.");
            int size = Math.min(32 * 1024, data.length - offset);
            pending.write(header("DATA", size));
            pending.write(data, offset, size);
            offset += size;
            pending = flush(pending, false);
            int percent = (int) (offset * 100L / data.length);
            if (progress != null && percent != last) progress.update("جارٍ النقل " + percent + "%");
            last = percent;
        }
        pending.write(header("DONE", (int) (System.currentTimeMillis() / 1000)));
        flush(pending, true);
        ByteArrayOutputStream reply = new ByteArrayOutputStream();
        byte[] chunk;
        while (reply.size() < 8 && (chunk = read()) != null) reply.write(chunk);
        if (!reply.toString("UTF-8").startsWith("OKAY")) throw new Fail("رفض التلفاز حفظ الملف.");
        write(header("QUIT", 0), 8);
        finish();
    }

    /** Sends full packets and returns what is left over. */
    private ByteArrayOutputStream flush(ByteArrayOutputStream pending, boolean all) throws IOException {
        byte[] bytes = pending.toByteArray();
        int offset = 0;
        while (bytes.length - offset >= maxPayload || (all && offset < bytes.length)) {
            int size = Math.min(maxPayload, bytes.length - offset);
            write(Arrays.copyOfRange(bytes, offset, offset + size), size);
            offset += size;
        }
        ByteArrayOutputStream rest = new ByteArrayOutputStream();
        rest.write(bytes, offset, bytes.length - offset);
        return rest;
    }
}
