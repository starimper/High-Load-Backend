package kz.kbtu.pastebin.rest.cache;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import kz.kbtu.pastebin.core.PasteService;

import java.io.*;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.time.Instant;

/** Small RESP2 adapter. Cache errors are surfaced as disconnected so callers fall back locally. */
final class RedisPasteCache {
    private static final ObjectMapper JSON = new ObjectMapper();
    private final String host;
    private final int port;
    RedisPasteCache(String host, int port) { this.host = host; this.port = port; }

    Result get(String key) {
        try {
            Object raw = command("GET", "paste:" + key);
            if (raw == null) return new Result(true, false, null);
            String value = raw.toString();
            if (value.equals("!missing")) return new Result(true, true, null);
            JsonNode n = JSON.readTree(value);
            return new Result(true, false, new PasteService.Paste(n.get("key").asText(), n.get("content").asText(),
                    Instant.parse(n.get("createdAt").asText()), Instant.parse(n.get("expiresAt").asText())));
        } catch (Exception e) { return new Result(false, false, null); }
    }

    void put(PasteService.Paste paste) {
        try {
            String value = JSON.writeValueAsString(java.util.Map.of("key", paste.key(), "content", paste.content(),
                    "createdAt", paste.createdAt().toString(), "expiresAt", paste.expiresAt().toString()));
            long ttl = Math.max(1, Math.min(86_400, java.time.Duration.between(Instant.now(), paste.expiresAt()).getSeconds()));
            command("SET", "paste:" + paste.key(), value, "EX", Long.toString(ttl));
        } catch (Exception ignored) { }
    }

    void putMissing(String key) { try { command("SET", "paste:" + key, "!missing", "EX", "30"); } catch (Exception ignored) { } }

    private Object command(String... args) throws IOException {
        try (Socket socket = new Socket()) {
            socket.connect(new java.net.InetSocketAddress(host, port), 25);
            socket.setSoTimeout(25);
            BufferedOutputStream out = new BufferedOutputStream(socket.getOutputStream());
            out.write(("*" + args.length + "\r\n").getBytes(StandardCharsets.US_ASCII));
            for (String arg : args) {
                byte[] b = arg.getBytes(StandardCharsets.UTF_8);
                out.write(("$" + b.length + "\r\n").getBytes(StandardCharsets.US_ASCII)); out.write(b);
                out.write("\r\n".getBytes(StandardCharsets.US_ASCII));
            }
            out.flush(); return read(new BufferedInputStream(socket.getInputStream()));
        }
    }

    private Object read(InputStream in) throws IOException {
        int type = in.read(); if (type < 0) throw new EOFException();
        String line = line(in);
        if (type == '+') return line;
        if (type == '-') throw new IOException("Redis error");
        if (type == ':') return Long.parseLong(line);
        if (type == '$') {
            int n = Integer.parseInt(line); if (n < 0) return null;
            byte[] b = in.readNBytes(n); if (b.length != n) throw new EOFException(); in.read(); in.read();
            return new String(b, StandardCharsets.UTF_8);
        }
        throw new IOException("Unexpected Redis response");
    }

    private String line(InputStream in) throws IOException {
        ByteArrayOutputStream b = new ByteArrayOutputStream(); int c;
        while ((c = in.read()) != -1) { if (c == '\r') { if (in.read() != '\n') throw new IOException("Bad RESP line"); return b.toString(StandardCharsets.US_ASCII); } b.write(c); }
        throw new EOFException();
    }
    record Result(boolean connected, boolean negative, PasteService.Paste paste) {}
}
