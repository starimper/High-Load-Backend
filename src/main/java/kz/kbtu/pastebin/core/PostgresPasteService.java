package kz.kbtu.pastebin.core;

import com.zaxxer.hikari.HikariConfig;
import com.zaxxer.hikari.HikariDataSource;
import org.flywaydb.core.Flyway;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.sql.*;
import java.time.Instant;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.HexFormat;
import java.util.UUID;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicLong;

public final class PostgresPasteService extends PasteService implements AutoCloseable {
    private final HikariDataSource dataSource;
    private final HikariDataSource readDataSource;
    private final Path blobDirectory;
    private final int cleanupBatchSize;
    private final AtomicLong replicaFallbacks = new AtomicLong();

    public PostgresPasteService(String url, String user, String password) { this(url, null, user, password, 10, 10, 5000, Path.of("data", "blobs")); }

    public PostgresPasteService(String url, String user, String password, int maxPoolSize) { this(url, null, user, password, maxPoolSize, maxPoolSize, 5000, Path.of("data", "blobs")); }

    public PostgresPasteService(String url, String user, String password, int maxPoolSize, Path blobDirectory) {
        this(url, null, user, password, maxPoolSize, maxPoolSize, 5000, blobDirectory);
    }

    /** Primary handles writes/migrations; an optional streaming replica handles GETs. */
    public PostgresPasteService(String url, String readUrl, String user, String password, int maxPoolSize, Path blobDirectory) {
        this(url, readUrl, user, password, maxPoolSize, maxPoolSize, 5000, blobDirectory);
    }

    public PostgresPasteService(String url, String readUrl, String user, String password,
                                int writePoolSize, int readPoolSize, int cleanupBatchSize, Path blobDirectory) {
        this.blobDirectory = blobDirectory;
        this.cleanupBatchSize = Math.max(100, cleanupBatchSize);
        try { Files.createDirectories(blobDirectory); } catch (java.io.IOException e) { throw unavailable("cannot create blob directory", e); }
        this.dataSource = pool(url, user, password, Math.max(2, writePoolSize), "pastebin-postgres-write");
        this.readDataSource = readUrl == null || readUrl.isBlank() ? dataSource
                : pool(readUrl, user, password, Math.max(2, readPoolSize), "pastebin-postgres-read");
        try { Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate(); }
        catch (RuntimeException e) { close(); throw unavailable("cannot migrate PostgreSQL schema: " + e.getMessage(), e); }
    }

    private static HikariDataSource pool(String url, String user, String password, int size, String name) {
        HikariConfig config = new HikariConfig();
        config.setJdbcUrl(url); config.setUsername(user); config.setPassword(password);
        config.setMaximumPoolSize(size); config.setMinimumIdle(Math.min(2, size));
        config.setConnectionTimeout(5_000); config.setValidationTimeout(2_000);
        config.setInitializationFailTimeout(10_000);
        config.setPoolName(name); config.setReadOnly(name.endsWith("read"));
        config.setLeakDetectionThreshold(5_000);
        return new HikariDataSource(config);
    }

    private Connection connection() throws SQLException { return dataSource.getConnection(); }
    private Connection readConnection() throws SQLException { return readDataSource.getConnection(); }

    public boolean ready() {
        try (Connection c = connection(); Statement s = c.createStatement()) {
            s.execute("SELECT 1"); return true;
        } catch (SQLException e) { return false; }
    }

    @Override public Created create(String content, long ttlSeconds, String idempotencyKey) {
        validate(content, ttlSeconds);
        if (idempotencyKey != null && idempotencyKey.length() > 200)
            throw new ServiceException(ErrorCode.INVALID_ARGUMENT, "Idempotency-Key is too long");
        String fingerprint = fingerprint(content, ttlSeconds);
        try (Connection c = connection()) {
            c.setAutoCommit(false);
            try {
                if (idempotencyKey != null && !idempotencyKey.isBlank()) {
                    try (PreparedStatement purge = c.prepareStatement("DELETE FROM idempotency_keys WHERE idem_key=? AND created_at < now()-interval '1 hour'")) {
                        purge.setString(1, idempotencyKey); purge.executeUpdate();
                    }
                    try (PreparedStatement p = c.prepareStatement("INSERT INTO idempotency_keys(idem_key,fingerprint,created_at) VALUES (?,?,now()) ON CONFLICT (idem_key) DO NOTHING")) {
                        p.setString(1, idempotencyKey); p.setString(2, fingerprint);
                        if (p.executeUpdate() == 0) {
                            try (PreparedStatement q = c.prepareStatement("SELECT fingerprint,paste_key FROM idempotency_keys WHERE idem_key=? FOR UPDATE")) {
                                q.setString(1, idempotencyKey);
                                try (ResultSet r = q.executeQuery()) {
                                    if (!r.next()) { c.rollback(); return create(content, ttlSeconds, idempotencyKey); }
                                    if (!fingerprint.equals(r.getString(1))) throw new ServiceException(ErrorCode.IDEMPOTENCY_KEY_REUSED, "this Idempotency-Key was already used with a different request");
                                    String key = r.getString(2);
                                    if (key == null) { c.rollback(); return create(content, ttlSeconds, idempotencyKey); }
                                    Instant expires = snippetExpires(c, key);
                                    if (!expires.isAfter(Instant.now())) {
                                        try (PreparedStatement d = c.prepareStatement("DELETE FROM idempotency_keys WHERE idem_key=?")) {
                                            d.setString(1, idempotencyKey);
                                            d.executeUpdate();
                                        }
                                        c.commit();
                                        return create(content, ttlSeconds, idempotencyKey);
                                    }
                                    c.commit(); return new Created(key, expires, true);
                                }
                            }
                        }
                    }
                    Created created = insert(c, content, ttlSeconds);
                    try (PreparedStatement u = c.prepareStatement("UPDATE idempotency_keys SET paste_key=? WHERE idem_key=?")) {
                        u.setString(1, created.key()); u.setString(2, idempotencyKey); u.executeUpdate();
                    }
                    c.commit(); return created;
                }
                Created created = insert(c, content, ttlSeconds); c.commit(); return created;
            } catch (RuntimeException | SQLException e) { try { c.rollback(); } catch (SQLException ignored) { } throw e; }
        } catch (ServiceException e) { throw e; }
        catch (SQLException e) { throw unavailable("PostgreSQL create failed: " + e.getMessage(), e); }
    }

    private Created insert(Connection c, String content, long ttlSeconds) throws SQLException {
        Instant now = Instant.now(); Instant expires = now.plusSeconds(ttlSeconds);
        byte[] bytes = content.getBytes(StandardCharsets.UTF_8);
        for (int i = 0; i < 10; i++) {
            String key = KeyGenerator.RANDOM_BASE62.next();
            UUID blobId = bytes.length > 64 * 1024 ? UUID.randomUUID() : null;
            if (blobId != null) writeBlob(blobId, bytes);
            try (PreparedStatement p = c.prepareStatement("INSERT INTO snippets(paste_key,created_at,expires_at,size_bytes,content,blob_id) VALUES (?,?,?,?,?,?) ON CONFLICT DO NOTHING")) {
                p.setString(1, key); p.setTimestamp(2, Timestamp.from(now)); p.setTimestamp(3, Timestamp.from(expires)); p.setInt(4, bytes.length);
                if (blobId == null) p.setString(5, content); else p.setNull(5, Types.LONGVARCHAR);
                if (blobId == null) p.setNull(6, Types.OTHER); else p.setObject(6, blobId);
                if (p.executeUpdate() == 1) return new Created(key, expires, false);
            }
            if (blobId != null) deleteBlob(blobId);
        }
        throw new ServiceException(ErrorCode.UNAVAILABLE, "could not find a free key");
    }

    @Override public Paste get(String key) {
        try {
            return getFrom(readConnection(), key);
        } catch (ServiceException e) {
            // A streaming replica can lag immediately after POST. Retry the
            // primary so the public API preserves read-after-write semantics.
            if (readDataSource != dataSource && (e.code() == ErrorCode.NOT_FOUND || e.code() == ErrorCode.UNAVAILABLE))
                try { replicaFallbacks.incrementAndGet(); return getFrom(connection(), key); } catch (SQLException sql) { throw unavailable("PostgreSQL primary read failed", sql); }
            throw e;
        } catch (SQLException e) { throw unavailable("PostgreSQL read failed: " + e.getMessage(), e); }
    }

    private Paste getFrom(Connection c, String key) throws SQLException {
        try (c; PreparedStatement p = c.prepareStatement("SELECT paste_key,content,blob_id,created_at,expires_at FROM snippets WHERE paste_key=? AND expires_at>now()")) {
            p.setString(1, key);
            try (ResultSet r = p.executeQuery()) {
                if (!r.next()) throw new ServiceException(ErrorCode.NOT_FOUND, "snippet not found");
                String content = r.getString(2); UUID blobId = (UUID) r.getObject(3);
                if (content == null && blobId != null) content = readBlob(blobId);
                if (content == null) throw unavailable("snippet content is missing", null);
                return new Paste(r.getString(1), content, r.getTimestamp(4).toInstant(), r.getTimestamp(5).toInstant());
            }
        }
    }

    @Override public int purgeExpired() {
        int removed = 0;
        try (Connection c = connection();
             PreparedStatement deleteSnippets = c.prepareStatement(
                     "WITH doomed AS (SELECT paste_key FROM snippets WHERE expires_at<=now() ORDER BY expires_at LIMIT ?) " +
                     "DELETE FROM snippets s USING doomed d WHERE s.paste_key=d.paste_key RETURNING s.blob_id");
             PreparedStatement deleteIdempotency = c.prepareStatement(
                     "DELETE FROM idempotency_keys WHERE ctid IN " +
                     "(SELECT ctid FROM idempotency_keys WHERE created_at<now()-interval '1 hour' LIMIT ?)");) {
            while (true) {
                List<UUID> blobs = new ArrayList<>();
                int rowsInBatch = 0;
                deleteSnippets.setInt(1, cleanupBatchSize);
                try (ResultSet r = deleteSnippets.executeQuery()) {
                    while (r.next()) {
                        rowsInBatch++;
                        if (r.getObject(1) != null) blobs.add((UUID) r.getObject(1));
                    }
                }
                blobs.forEach(this::deleteBlob);
                removed += rowsInBatch;
                if (rowsInBatch < cleanupBatchSize) {
                    // Rows without external blobs still count; determine whether the batch was full
                    // without turning cleanup back into one unbounded DELETE.
                    try (PreparedStatement count = c.prepareStatement("SELECT 1 FROM snippets WHERE expires_at<=now() LIMIT 1");
                         ResultSet r = count.executeQuery()) {
                        if (!r.next()) break;
                    }
                }
                if (rowsInBatch == 0) {
                    try (PreparedStatement count = c.prepareStatement("SELECT 1 FROM snippets WHERE expires_at<=now() LIMIT 1");
                         ResultSet r = count.executeQuery()) { if (!r.next()) break; }
                }
            }
            deleteIdempotency.setInt(1, cleanupBatchSize);
            while (deleteIdempotency.executeUpdate() == cleanupBatchSize) { }
            deleteOrphanBlobs(c);
            return removed;
        } catch (SQLException e) { throw unavailable("PostgreSQL cleanup failed", e); }
    }
    public long replicaFallbacks() { return replicaFallbacks.get(); }
    public HikariPoolSnapshot poolSnapshot() {
        return new HikariPoolSnapshot(dataSource.getHikariPoolMXBean().getActiveConnections(),
                dataSource.getHikariPoolMXBean().getIdleConnections(),
                dataSource.getHikariPoolMXBean().getThreadsAwaitingConnection(),
                readDataSource == dataSource ? 0 : readDataSource.getHikariPoolMXBean().getThreadsAwaitingConnection());
    }
    public record HikariPoolSnapshot(int activeWrite, int idleWrite, int waitingWrite, int waitingRead) {}
    @Override public int size() { try (Connection c=readConnection(); Statement s=c.createStatement(); ResultSet r=s.executeQuery("SELECT count(*) FROM snippets WHERE expires_at>now()")) { r.next(); return r.getInt(1); } catch(SQLException e){ throw unavailable("PostgreSQL count failed",e); } }
    @Override public Map<String,Integer> contentCounts() {
        Map<String,Integer> counts = new java.util.HashMap<>();
        try (Connection c = readConnection(); Statement s = c.createStatement(); ResultSet r = s.executeQuery("SELECT content,count(*) FROM snippets WHERE expires_at>now() GROUP BY content")) {
            while (r.next()) counts.put(r.getString(1), r.getInt(2)); return counts;
        } catch (SQLException e) { throw unavailable("PostgreSQL content count failed", e); }
    }
    @Override public void clear() { try (Connection c=connection(); Statement s=c.createStatement()){ s.executeUpdate("DELETE FROM idempotency_keys"); s.executeUpdate("DELETE FROM snippets"); } catch(SQLException e){ throw unavailable("PostgreSQL clear failed",e); } }
    @Override public void close() { if (readDataSource != dataSource) readDataSource.close(); dataSource.close(); }

    private Instant snippetExpires(Connection c, String key) throws SQLException {
        try (PreparedStatement p=c.prepareStatement("SELECT expires_at FROM snippets WHERE paste_key=?")){ p.setString(1,key); try(ResultSet r=p.executeQuery()){ if(!r.next()) throw new ServiceException(ErrorCode.UNAVAILABLE,"idempotency record points to missing snippet"); return r.getTimestamp(1).toInstant(); }}
    }
    private static void validate(String content,long ttl){ if(content==null||content.isEmpty()) throw new ServiceException(ErrorCode.INVALID_ARGUMENT,"content is empty"); if(ttl<MIN_TTL_SECONDS||ttl>MAX_TTL_SECONDS) throw new ServiceException(ErrorCode.INVALID_ARGUMENT,"ttl_seconds must be between 600 and 2592000"); if(content.getBytes(StandardCharsets.UTF_8).length>MAX_BYTES) throw new ServiceException(ErrorCode.TOO_LARGE,"content is larger than 1 MB"); }
    private static String fingerprint(String content,long ttl){ try { MessageDigest m=MessageDigest.getInstance("SHA-256"); m.update((ttl+":"+content).getBytes(StandardCharsets.UTF_8)); return HexFormat.of().formatHex(m.digest()); } catch(Exception e){ throw new IllegalStateException(e); } }
    private static ServiceException unavailable(String message, Throwable cause){ return new ServiceException(ErrorCode.UNAVAILABLE,message); }

    private void writeBlob(UUID id, byte[] bytes) {
        Path tmp = blobDirectory.resolve(id + ".tmp"), target = blobDirectory.resolve(id + ".blob");
        try { Files.write(tmp, bytes); Files.move(tmp, target, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING); }
        catch (java.io.IOException e) { try { Files.deleteIfExists(tmp); } catch (java.io.IOException ignored) { } throw unavailable("cannot store large snippet", e); }
    }
    private String readBlob(UUID id) {
        try { return Files.readString(blobDirectory.resolve(id + ".blob"), StandardCharsets.UTF_8); }
        catch (java.io.IOException e) { throw unavailable("cannot read large snippet", e); }
    }
    private void deleteBlob(UUID id) { try { Files.deleteIfExists(blobDirectory.resolve(id + ".blob")); } catch (java.io.IOException ignored) { } }

    private void deleteOrphanBlobs(Connection c) {
        try {
            java.util.Set<String> live = new java.util.HashSet<>();
            try (Statement s = c.createStatement(); ResultSet r = s.executeQuery("SELECT blob_id FROM snippets WHERE blob_id IS NOT NULL")) {
                while (r.next()) live.add(String.valueOf(r.getObject(1)));
            }
            try (var files = Files.list(blobDirectory)) {
                files.filter(p -> p.getFileName().toString().endsWith(".blob")).forEach(p -> {
                    try {
                        String id = p.getFileName().toString().replace(".blob", "");
                        if (!live.contains(id) && Files.getLastModifiedTime(p).toInstant().isBefore(Instant.now().minusSeconds(3600))) Files.deleteIfExists(p);
                    } catch (java.io.IOException ignored) { }
                });
            }
        } catch (SQLException | java.io.IOException ignored) { }
    }
}
