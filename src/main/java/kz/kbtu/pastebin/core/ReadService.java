package kz.kbtu.pastebin.core;

public final class ReadService {
    private final PasteService storage;

    public ReadService(PasteService storage) {
        this.storage = java.util.Objects.requireNonNull(storage, "storage");
    }

    public PasteService.Paste get(String key) { return storage.get(key); }
    public boolean ready() { return !(storage instanceof PostgresPasteService pg) || pg.ready(); }
    public int size() { return storage.size(); }
    public java.util.Map<String, Integer> contentCounts() { return storage.contentCounts(); }
}
