package kz.kbtu.pastebin.rest.cache;

import kz.kbtu.pastebin.core.PasteService;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.atomic.AtomicLong;

/** Bounded cache-aside cache, with optional shared Redis entries and short negative TTLs. */
public final class SnippetCache {
    private static final int MAX_ENTRIES = 10_000;
    private static final int MAX_CACHEABLE_BYTES = 64 * 1024;
    private static final Duration NEGATIVE_TTL = Duration.ofSeconds(30);
    private final Map<String, Entry> entries = new LinkedHashMap<>(128, .75f, true);
    private final RedisPasteCache redis;
    private final AtomicLong hits = new AtomicLong();
    private final AtomicLong misses = new AtomicLong();

    private sealed interface Entry permits Hit, Miss { Instant expiresAt(); }
    private record Hit(PasteService.Paste paste, Instant expiresAt) implements Entry {}
    private record Miss(Instant expiresAt) implements Entry {}

    public SnippetCache() {
        String host = System.getenv("REDIS_HOST");
        redis = host == null || host.isBlank() ? null : new RedisPasteCache(host,
                Integer.parseInt(System.getenv().getOrDefault("REDIS_PORT", "6379")));
    }

    public PasteService.Paste get(String key) {
        synchronized (entries) {
            Entry local = entries.get(key);
            if (local != null && local.expiresAt().isAfter(Instant.now())) {
                hits.incrementAndGet(); return local instanceof Hit h ? h.paste() : null;
            }
            if (local != null) entries.remove(key);
        }
        if (redis != null) {
            RedisPasteCache.Result shared = redis.get(key);
            if (shared.connected()) {
                if (shared.negative()) { hits.incrementAndGet(); remember(key, new Miss(Instant.now().plus(NEGATIVE_TTL))); return null; }
                if (shared.paste() != null && shared.paste().expiresAt().isAfter(Instant.now())) {
                    hits.incrementAndGet(); remember(key, new Hit(shared.paste(), shared.paste().expiresAt())); return shared.paste();
                }
            }
        }
        misses.incrementAndGet(); return null;
    }

    public boolean containsNegative(String key) {
        synchronized (entries) {
            Entry e = entries.get(key);
            if (e != null && e.expiresAt().isAfter(Instant.now())) return e instanceof Miss;
            if (e != null) entries.remove(key);
        }
        if (redis == null) return false;
        RedisPasteCache.Result shared = redis.get(key);
        if (!shared.connected()) return false;
        if (shared.negative()) { hits.incrementAndGet(); remember(key, new Miss(Instant.now().plus(NEGATIVE_TTL))); return true; }
        if (shared.paste() != null && shared.paste().expiresAt().isAfter(Instant.now())) remember(key, new Hit(shared.paste(), shared.paste().expiresAt()));
        return false;
    }

    public void put(PasteService.Paste paste) {
        if (paste.content().getBytes(java.nio.charset.StandardCharsets.UTF_8).length > MAX_CACHEABLE_BYTES) return;
        Instant expiry = paste.expiresAt().isBefore(Instant.now().plus(Duration.ofDays(1)))
                ? paste.expiresAt() : Instant.now().plus(Duration.ofDays(1));
        remember(paste.key(), new Hit(paste, expiry));
        if (redis != null) redis.put(paste);
    }

    public void putNegative(String key) {
        remember(key, new Miss(Instant.now().plus(NEGATIVE_TTL)));
        if (redis != null) redis.putMissing(key);
    }

    public long hits() { return hits.get(); }
    public long misses() { return misses.get(); }
    public int size() { synchronized (entries) { return entries.size(); } }
    public void clear() { synchronized (entries) { entries.clear(); } }

    private void remember(String key, Entry value) {
        synchronized (entries) {
            entries.put(key, value);
            while (entries.size() > MAX_ENTRIES) entries.remove(entries.keySet().iterator().next());
        }
    }
}
