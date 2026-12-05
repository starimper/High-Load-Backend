package kz.kbtu.pastebin.core;

public final class WriteService {
    private final PasteService storage;

    public WriteService(PasteService storage) {
        this.storage = java.util.Objects.requireNonNull(storage, "storage");
    }

    public PasteService.Created create(String content, long ttlSeconds, String idempotencyKey) {
        return storage.create(content, ttlSeconds, idempotencyKey);
    }

    public int purgeExpired() { return storage.purgeExpired(); }
    public void clear() { storage.clear(); }
}
