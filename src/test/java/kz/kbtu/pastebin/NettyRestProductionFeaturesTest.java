package kz.kbtu.pastebin;

import kz.kbtu.pastebin.core.FaultInjector;
import kz.kbtu.pastebin.core.PasteService;
import kz.kbtu.pastebin.rest.server.NettyRestPastebinServer;
import org.junit.jupiter.api.Test;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;

import static org.junit.jupiter.api.Assertions.*;

/** Verifies the production-oriented REST behavior added on top of the protocol demo. */
class NettyRestProductionFeaturesTest {
    @Test
    void restHasHealthDefaultTtlEtagAndNotModified() throws Exception {
        PasteService service = new PasteService();
        try (NettyRestPastebinServer server = new NettyRestPastebinServer(0, service, FaultInjector.NONE,
                "http://localhost/", 4, null, 0).start()) {
            String base = "http://127.0.0.1:" + server.port();
            HttpClient client = HttpClient.newHttpClient();
            HttpResponse<String> health = client.send(HttpRequest.newBuilder(URI.create(base + "/healthz")).GET().build(), HttpResponse.BodyHandlers.ofString());
            assertEquals(200, health.statusCode());
            HttpResponse<String> home = client.send(HttpRequest.newBuilder(URI.create(base + "/")).GET().build(), HttpResponse.BodyHandlers.ofString());
            assertEquals(200, home.statusCode());
            assertTrue(home.body().contains("Create snippet"));
            HttpResponse<String> created = client.send(HttpRequest.newBuilder(URI.create(base + "/v1/pastes"))
                    .header("Content-Type", "application/json").header("Idempotency-Key", "rest-feature-test")
                    .POST(HttpRequest.BodyPublishers.ofString("{\"content\":\"cache me\"}"))
                    .build(), HttpResponse.BodyHandlers.ofString());
            assertEquals(201, created.statusCode());
            String key = created.body().replaceFirst(".*\\\"key\\\":\\\"([A-Za-z0-9]{8})\\\".*", "$1");
            HttpResponse<String> browser = client.send(HttpRequest.newBuilder(URI.create(base + "/" + key)).GET().build(), HttpResponse.BodyHandlers.ofString());
            assertEquals(200, browser.statusCode());
            assertTrue(browser.body().contains("cache me"));
            HttpResponse<String> missing = client.send(HttpRequest.newBuilder(URI.create(base + "/p/ABCDEFGH")).GET().build(), HttpResponse.BodyHandlers.ofString());
            assertEquals(404, missing.statusCode());
            HttpResponse<String> first = client.send(HttpRequest.newBuilder(URI.create(base + "/v1/pastes/" + key)).GET().build(), HttpResponse.BodyHandlers.ofString());
            assertEquals(200, first.statusCode());
            assertNotNull(first.headers().firstValue("ETag").orElse(null));
            assertTrue(first.headers().firstValue("Cache-Control").orElse("").contains("max-age="));
            HttpResponse<String> cached = client.send(HttpRequest.newBuilder(URI.create(base + "/v1/pastes/" + key))
                    .header("If-None-Match", first.headers().firstValue("ETag").orElseThrow()).GET().build(), HttpResponse.BodyHandlers.ofString());
            assertEquals(304, cached.statusCode());
            assertEquals(1, service.size());
        }
    }
}
