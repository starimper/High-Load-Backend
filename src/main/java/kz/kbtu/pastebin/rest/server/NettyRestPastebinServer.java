package kz.kbtu.pastebin.rest.server;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.netty.bootstrap.ServerBootstrap;
import io.netty.buffer.ByteBuf;
import io.netty.channel.*;
import io.netty.channel.nio.NioEventLoopGroup;
import io.netty.channel.socket.SocketChannel;
import io.netty.channel.socket.nio.NioServerSocketChannel;
import io.netty.handler.codec.http.*;
import io.netty.handler.codec.http.HttpHeaderNames;
import io.netty.handler.codec.http.HttpHeaderValues;
import io.netty.handler.codec.http.HttpUtil;
import io.netty.handler.codec.http2.HttpConversionUtil;
import io.netty.handler.ssl.SslContext;
import io.netty.util.CharsetUtil;
import kz.kbtu.pastebin.core.ErrorCode;
import kz.kbtu.pastebin.core.FaultInjector;
import kz.kbtu.pastebin.core.PasteService;
import kz.kbtu.pastebin.core.ReadService;
import kz.kbtu.pastebin.core.ServiceException;
import kz.kbtu.pastebin.core.WriteService;
import kz.kbtu.pastebin.rest.cache.SnippetCache;
import kz.kbtu.pastebin.events.KafkaPasteEventPublisher;
import kz.kbtu.pastebin.events.KafkaPasteEventConsumer;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.net.InetSocketAddress;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicLong;
import java.util.zip.GZIPInputStream;
import java.util.zip.GZIPOutputStream;

/** Netty HTTP/1.1 REST adapter used for the fair protocol benchmark. */
public final class NettyRestPastebinServer implements AutoCloseable {
    private static final String PATH = "/v1/pastes";
    private static final int MAX_REQUEST_BYTES = 1_100_000; // 1 MiB content plus JSON/header overhead
    private static final int APPLICATION_QUEUE_CAPACITY = 256;
    private final ReadService readService;
    private final WriteService writeService;
    private final FaultInjector faults;
    private final String baseUrl;
    private final int requestedPort;
    private final int threads;
    private final SslContext sslContext;
    private final int rateLimitPerMinute;
    private final EventLoopGroup acceptor = new NioEventLoopGroup(1);
    private final EventLoopGroup workers = new NioEventLoopGroup(2);
    private final ExecutorService application;
    private final ObjectMapper mapper = new ObjectMapper();
    private final SnippetCache cache = new SnippetCache();
    private final KafkaPasteEventPublisher events;
    private final KafkaPasteEventConsumer eventConsumer;
    private final ConcurrentHashMap<String, RateBucket> rateBuckets = new ConcurrentHashMap<>();
    private final AtomicLong requests = new AtomicLong();
    private final AtomicLong errors = new AtomicLong();
    private final AtomicLong rateLimited = new AtomicLong();
    private final AtomicLong notFound = new AtomicLong();
    private Channel server;

    public NettyRestPastebinServer(int port, PasteService service, FaultInjector faults, String baseUrl, int threads) {
        this(port, service, faults, baseUrl, threads, null);
    }

    public NettyRestPastebinServer(int port, PasteService service, FaultInjector faults, String baseUrl, int threads,
                                   SslContext sslContext) {
        this(port, service, faults, baseUrl, threads, sslContext, 0);
    }

    public NettyRestPastebinServer(int port, PasteService service, FaultInjector faults, String baseUrl, int threads,
                                   SslContext sslContext, int rateLimitPerMinute) {
        this(port, new ReadService(service), new WriteService(service), faults, baseUrl, threads, sslContext, rateLimitPerMinute);
    }

    public NettyRestPastebinServer(int port, ReadService readService, WriteService writeService,
                                   FaultInjector faults, String baseUrl, int threads,
                                   SslContext sslContext, int rateLimitPerMinute) {
        this.requestedPort = port;
        this.readService = java.util.Objects.requireNonNull(readService, "readService");
        this.writeService = java.util.Objects.requireNonNull(writeService, "writeService");
        this.faults = faults;
        this.baseUrl = baseUrl;
        this.threads = threads;
        this.sslContext = sslContext;
        this.rateLimitPerMinute = Math.max(0, rateLimitPerMinute);
        String brokers = System.getenv("KAFKA_BOOTSTRAP_SERVERS");
        String topic = System.getenv().getOrDefault("KAFKA_TOPIC", "paste-events");
        this.events = brokers == null || brokers.isBlank() ? null : new KafkaPasteEventPublisher(brokers, topic);
        this.eventConsumer = brokers == null || brokers.isBlank() ? null : new KafkaPasteEventConsumer(brokers, topic);
        this.application = new ThreadPoolExecutor(threads, threads, 0L, TimeUnit.MILLISECONDS,
                new ArrayBlockingQueue<>(APPLICATION_QUEUE_CAPACITY), new ThreadPoolExecutor.AbortPolicy());
    }

    public NettyRestPastebinServer start() throws InterruptedException {
        server = new ServerBootstrap().group(acceptor, workers).channel(NioServerSocketChannel.class)
                .childOption(ChannelOption.TCP_NODELAY, true)
                .childHandler(new ChannelInitializer<SocketChannel>() {
                    @Override protected void initChannel(SocketChannel ch) {
                        if (sslContext != null) ch.pipeline().addLast(sslContext.newHandler(ch.alloc()));
                        ch.pipeline().addLast(new HttpServerCodec(), new HttpObjectAggregator(MAX_REQUEST_BYTES),
                                new Handler());
                    }
        }).bind(System.getProperty("pastebin.bind", "0.0.0.0"), requestedPort).sync().channel();
        return this;
    }

    public int port() { return ((InetSocketAddress) server.localAddress()).getPort(); }

    public void stop() {
        if (server != null) server.close();
        acceptor.shutdownGracefully();
        workers.shutdownGracefully();
        application.shutdownNow();
        if (events != null) events.close();
        if (eventConsumer != null) eventConsumer.close();
    }

    @Override public void close() { stop(); }

    private final class Handler extends SimpleChannelInboundHandler<FullHttpRequest> {
        @Override protected void channelRead0(ChannelHandlerContext ctx, FullHttpRequest req) {
            req.retain();
            try {
                application.execute(() -> { try { handle(ctx, req); } finally { req.release(); } });
            } catch (RejectedExecutionException e) {
                req.release();
                respond(ctx, req, 503, Map.of("error", "UNAVAILABLE", "message", "server is overloaded"), Map.of("Retry-After", "1"));
            }
        }

        private void handle(ChannelHandlerContext ctx, FullHttpRequest req) {
            requests.incrementAndGet();
            if (!allow(ctx, req)) {
                rateLimited.incrementAndGet();
                respond(ctx, req, 429, Map.of("error", "RATE_LIMITED", "message", "too many requests"), Map.of("Retry-After", "60"));
                return;
            }
            try {
                String path = new QueryStringDecoder(req.uri()).path();
                if (req.method().equals(HttpMethod.GET) && path.equals("/")) browserHome(ctx, req);
                else if (req.method().equals(HttpMethod.GET) && path.equals("/healthz"))
                    respond(ctx, req, 200, Map.of("status", "ok"));
                else if (req.method().equals(HttpMethod.GET) && path.equals("/readyz")) {
                    if (readService.ready()) respond(ctx, req, 200, Map.of("status", "ready"));
                    else respond(ctx, req, 503, Map.of("status", "not_ready"));
                }
                else if (req.method().equals(HttpMethod.GET) && path.equals("/metrics")) metrics(ctx, req);
                else if (req.method().equals(HttpMethod.GET) && path.startsWith("/p/")) browserPaste(ctx, req, path.substring(3));
                else if (req.method().equals(HttpMethod.GET) && path.matches("/[A-Za-z0-9]{8}")) browserPaste(ctx, req, path.substring(1));
                else if (req.method().equals(HttpMethod.POST) && path.equals(PATH)) create(ctx, req);
                else if (req.method().equals(HttpMethod.GET) && path.startsWith(PATH + "/"))
                    get(ctx, req, path.substring(PATH.length() + 1));
                else respond(ctx, req, 404, Map.of("error", "NOT_FOUND", "message", "unknown path"));
            } catch (ServiceException e) { if (e.code() == ErrorCode.NOT_FOUND) notFound.incrementAndGet(); errors.incrementAndGet(); respondError(ctx, req, e); }
            catch (Exception e) { errors.incrementAndGet(); respond(ctx, req, 400, Map.of("error", "INVALID_ARGUMENT", "message", String.valueOf(e.getMessage()))); }
        }

        private boolean allow(ChannelHandlerContext ctx, FullHttpRequest req) {
            if (rateLimitPerMinute == 0) return true;
            String ip = ((InetSocketAddress) ctx.channel().remoteAddress()).getAddress().getHostAddress();
            RateBucket bucket = rateBuckets.computeIfAbsent(ip, k -> new RateBucket());
            return bucket.allow(rateLimitPerMinute);
        }

        @Override public void exceptionCaught(ChannelHandlerContext ctx, Throwable cause) {
            if (cause instanceof io.netty.handler.codec.TooLongFrameException) {
                byte[] body = "{\"error\":\"TOO_LARGE\",\"message\":\"request body is too large\"}".getBytes(java.nio.charset.StandardCharsets.UTF_8);
                FullHttpResponse response = new DefaultFullHttpResponse(HttpVersion.HTTP_1_1, HttpResponseStatus.REQUEST_ENTITY_TOO_LARGE,
                        io.netty.buffer.Unpooled.wrappedBuffer(body));
                response.headers().set(HttpHeaderNames.CONTENT_TYPE, "application/json");
                HttpUtil.setContentLength(response, body.length);
                ctx.writeAndFlush(response).addListener(ChannelFutureListener.CLOSE);
            } else ctx.close();
        }

        private void create(ChannelHandlerContext ctx, FullHttpRequest req) throws Exception {
            byte[] body = readBody(req);
            faults.before();
            JsonNode json = mapper.readTree(body);
            if (json == null || !json.hasNonNull("content"))
                throw new ServiceException(ErrorCode.INVALID_ARGUMENT, "content is required");
            long ttl = json.hasNonNull("ttl_seconds") ? json.get("ttl_seconds").asLong() : PasteService.DEFAULT_TTL_SECONDS;
            var c = writeService.create(json.get("content").asText(), ttl,
                    req.headers().get("Idempotency-Key"));
            if (events != null && !c.replayed()) events.created(c.key(), c.expiresAt().toString());
            faults.after();
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("key", c.key()); out.put("url", baseUrl + c.key()); out.put("expires_at", c.expiresAt().toString());
            respond(ctx, req, 201, out);
        }

        private void get(ChannelHandlerContext ctx, FullHttpRequest req, String key) throws Exception {
            if (cache.containsNegative(key)) throw new ServiceException(ErrorCode.NOT_FOUND, "snippet not found");
            var p = cache.get(key);
            if (p == null) {
                try {
                    faults.before(); p = readService.get(key); faults.after(); cache.put(p);
                } catch (ServiceException e) {
                    if (e.code() == ErrorCode.NOT_FOUND) cache.putNegative(key);
                    throw e;
                }
            }
            String etag = etag(p);
            long maxAge = Math.max(0, Math.min(86_400, java.time.Duration.between(java.time.Instant.now(), p.expiresAt()).getSeconds()));
            Map<String, String> headers = Map.of("ETag", etag, "Cache-Control", "public, max-age=" + maxAge);
            if (etag.equals(req.headers().get(HttpHeaderNames.IF_NONE_MATCH))) { respondNotModified(ctx, req, headers); return; }
            respond(ctx, req, 200, Map.of("key", p.key(), "content", p.content(),
                    "created_at", p.createdAt().toString(), "expires_at", p.expiresAt().toString()), headers);
        }

        private String etag(PasteService.Paste p) {
            try {
                var md = java.security.MessageDigest.getInstance("SHA-256");
                return "\"" + java.util.HexFormat.of().formatHex(md.digest((p.key() + ":" + p.expiresAt() + ":" + p.content()).getBytes(java.nio.charset.StandardCharsets.UTF_8))) + "\"";
            } catch (java.security.NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
        }

        private void metrics(ChannelHandlerContext ctx, FullHttpRequest req) {
            respond(ctx, req, 200, Map.of("requests", requests.get(), "errors", errors.get(),
                    "not_found", notFound.get(), "rate_limited", rateLimited.get(),
                    "cache_hits", cache.hits(), "cache_misses", cache.misses(), "cache_entries", cache.size(),
                    "kafka_publish_failures", events == null ? 0 : events.failures(),
                    "kafka_events_processed", eventConsumer == null ? 0 : eventConsumer.processed(),
                    "kafka_consumer_failures", eventConsumer == null ? 0 : eventConsumer.failures()));
        }

        private void browserHome(ChannelHandlerContext ctx, FullHttpRequest req) {
            respondHtml(ctx, req, """
                    <!doctype html><html><head><meta charset="utf-8"><title>Local Pastebin</title>
                    <style>body{font:16px system-ui;max-width:760px;margin:40px auto;padding:0 20px}textarea{width:100%;height:280px}input,button{padding:10px;margin:8px 4px 8px 0}#result{margin-top:20px}</style></head>
                    <body><h1>Local Pastebin</h1><p>Create a text snippet and receive a local link.</p>
                    <textarea id="content" placeholder="Write or paste text here"></textarea><br>
                    <label>TTL seconds <input id="ttl" type="number" min="600" value="3600"></label>
                    <button id="create" onclick="createPaste()">Create snippet</button><div id="result"></div>
                    <script>
                    let browserIdempotencyKey=null,browserRequestSignature=null;
                    async function createPaste(){const result=document.getElementById('result');const button=document.getElementById('create');
                      const content=document.getElementById('content').value;const ttl=Number(document.getElementById('ttl').value);const signature=content+'\\n'+ttl;
                      if(browserRequestSignature!==signature){browserRequestSignature=signature;browserIdempotencyKey=crypto.randomUUID();}
                      const requestKey=browserIdempotencyKey;button.disabled=true;result.textContent='Creating...';
                      try{const r=await fetch('/v1/pastes',{method:'POST',headers:{'Content-Type':'application/json','Idempotency-Key':requestKey},body:JSON.stringify({content:content,ttl_seconds:ttl})});
                      const j=await r.json(); if(!r.ok) throw new Error(j.message||j.error); result.innerHTML=(j.replayed?'Already created: ':'Open snippet: ')+'<a href="/p/'+j.key+'">'+location.origin+'/p/'+j.key+'</a>';}
                      catch(e){result.textContent='Error: '+e.message+' Retry will reuse the same Idempotency-Key.';}finally{button.disabled=false;}}
                    </script></body></html>
                    """);
        }

        private void browserPaste(ChannelHandlerContext ctx, FullHttpRequest req, String key) {
            try {
                var p = readService.get(key);
                respondHtml(ctx, req, "<!doctype html><html><head><meta charset=\"utf-8\"><title>Paste " + html(p.key())
                        + "</title><style>body{font:16px system-ui;max-width:900px;margin:40px auto;padding:0 20px}pre{white-space:pre-wrap;background:#f4f4f4;padding:20px;border-radius:8px}</style></head><body><p><a href=\"/\">Create another</a></p><h1>Paste "
                        + html(p.key()) + "</h1><p>Expires: " + html(p.expiresAt().toString()) + "</p><pre>" + html(p.content()) + "</pre></body></html>");
            } catch (ServiceException e) { respondHtml(ctx, req, 404, "<!doctype html><h1>Not found</h1><p>" + html(e.getMessage()) + "</p>"); }
        }

        private void respondHtml(ChannelHandlerContext ctx, FullHttpRequest req, String html) {
            respondHtml(ctx, req, 200, html);
        }

        private void respondHtml(ChannelHandlerContext ctx, FullHttpRequest req, int status, String html) {
            byte[] bytes = html.getBytes(java.nio.charset.StandardCharsets.UTF_8);
            FullHttpResponse response = new DefaultFullHttpResponse(HttpVersion.HTTP_1_1, HttpResponseStatus.valueOf(status),
                    io.netty.buffer.Unpooled.wrappedBuffer(bytes));
            response.headers().set(HttpHeaderNames.CONTENT_TYPE, "text/html; charset=UTF-8");
            HttpUtil.setContentLength(response, bytes.length);
            boolean keepAlive = HttpUtil.isKeepAlive(req);
            if (keepAlive) response.headers().set(HttpHeaderNames.CONNECTION, HttpHeaderValues.KEEP_ALIVE);
            ctx.writeAndFlush(response).addListener(keepAlive ? ChannelFutureListener.CLOSE_ON_FAILURE : ChannelFutureListener.CLOSE);
        }

        private String html(String value) {
            return value == null ? "" : value.replace("&", "&amp;").replace("<", "&lt;")
                    .replace(">", "&gt;").replace("\"", "&quot;").replace("'", "&#39;");
        }

        private byte[] readBody(FullHttpRequest req) throws Exception {
            ByteBuf b = req.content();
            if (b.readableBytes() > MAX_REQUEST_BYTES) throw new ServiceException(ErrorCode.TOO_LARGE, "request body is too large");
            byte[] bytes = new byte[b.readableBytes()]; b.getBytes(b.readerIndex(), bytes);
            if (HttpHeaderValues.GZIP.contentEqualsIgnoreCase(req.headers().get(HttpHeaderNames.CONTENT_ENCODING)))
                try (GZIPInputStream in = new GZIPInputStream(new ByteArrayInputStream(bytes))) { return readLimited(in, MAX_REQUEST_BYTES); }
            return bytes;
        }

        private byte[] readLimited(java.io.InputStream in, int limit) throws java.io.IOException {
            ByteArrayOutputStream out = new ByteArrayOutputStream(Math.min(limit, 8192));
            byte[] chunk = new byte[8192]; int total = 0; int n;
            while ((n = in.read(chunk)) >= 0) {
                if (n == 0) continue;
                total += n; if (total > limit) throw new ServiceException(ErrorCode.TOO_LARGE, "decompressed request body is too large");
                out.write(chunk, 0, n);
            }
            return out.toByteArray();
        }

        private void respondError(ChannelHandlerContext ctx, FullHttpRequest req, ServiceException e) {
            int status = switch (e.code()) { case INVALID_ARGUMENT -> 400; case TOO_LARGE -> 413; case NOT_FOUND -> 404;
                case IDEMPOTENCY_KEY_REUSED -> 422; case UNAVAILABLE -> 503; };
            respond(ctx, req, status, Map.of("error", e.code().name(), "message", e.getMessage()),
                    e.code() == ErrorCode.UNAVAILABLE ? Map.of("Retry-After", "1") : Map.of());
        }

        private void respond(ChannelHandlerContext ctx, FullHttpRequest req, int status, Object payload) {
            respond(ctx, req, status, payload, Map.of());
        }

        private void respond(ChannelHandlerContext ctx, FullHttpRequest req, int status, Object payload, Map<String, String> extraHeaders) {
            try {
                byte[] bytes = mapper.writeValueAsBytes(payload);
                String accept = req.headers().get(HttpHeaderNames.ACCEPT_ENCODING);
                if (accept != null && accept.contains("gzip") && bytes.length > 1024) {
                    ByteArrayOutputStream out = new ByteArrayOutputStream(bytes.length / 2);
                    try (GZIPOutputStream gz = new GZIPOutputStream(out)) { gz.write(bytes); }
                    bytes = out.toByteArray();
                }
                FullHttpResponse response = new DefaultFullHttpResponse(HttpVersion.HTTP_1_1,
                        HttpResponseStatus.valueOf(status), io.netty.buffer.Unpooled.wrappedBuffer(bytes));
                response.headers().set(HttpHeaderNames.CONTENT_TYPE, "application/json");
                extraHeaders.forEach(response.headers()::set);
                if (accept != null && accept.contains("gzip") && bytes.length > 0 && payload != null
                        && bytes[0] == 0x1f) response.headers().set(HttpHeaderNames.CONTENT_ENCODING, "gzip");
                HttpUtil.setContentLength(response, bytes.length);
                boolean keepAlive = HttpUtil.isKeepAlive(req);
                if (keepAlive) response.headers().set(HttpHeaderNames.CONNECTION, HttpHeaderValues.KEEP_ALIVE);
                ctx.writeAndFlush(response).addListener(keepAlive ? ChannelFutureListener.CLOSE_ON_FAILURE : ChannelFutureListener.CLOSE);
            } catch (Exception e) { ctx.close(); }
        }

        private void respondNotModified(ChannelHandlerContext ctx, FullHttpRequest req, Map<String, String> headers) {
            FullHttpResponse response = new DefaultFullHttpResponse(HttpVersion.HTTP_1_1, HttpResponseStatus.NOT_MODIFIED);
            headers.forEach(response.headers()::set);
            boolean keepAlive = HttpUtil.isKeepAlive(req);
            if (keepAlive) response.headers().set(HttpHeaderNames.CONNECTION, HttpHeaderValues.KEEP_ALIVE);
            ctx.writeAndFlush(response).addListener(keepAlive ? ChannelFutureListener.CLOSE_ON_FAILURE : ChannelFutureListener.CLOSE);
        }
    }

    private static final class RateBucket {
        private long windowStart = System.currentTimeMillis();
        private int count;
        synchronized boolean allow(int limit) {
            long now = System.currentTimeMillis();
            if (now - windowStart >= 60_000) { windowStart = now; count = 0; }
            return ++count <= limit;
        }
    }
}
