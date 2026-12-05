package kz.kbtu.pastebin.events;

import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerRecord;
import java.util.Properties;
import java.util.concurrent.atomic.AtomicLong;

/** Best-effort asynchronous event publisher. PostgreSQL remains the source of truth. */
public final class KafkaPasteEventPublisher implements AutoCloseable {
    private final KafkaProducer<String, String> producer;
    private final String topic;
    private final AtomicLong failures = new AtomicLong();

    public KafkaPasteEventPublisher(String brokers, String topic) {
        this.topic = topic;
        Properties p = new Properties();
        p.put("bootstrap.servers", brokers);
        p.put("key.serializer", "org.apache.kafka.common.serialization.StringSerializer");
        p.put("value.serializer", "org.apache.kafka.common.serialization.StringSerializer");
        p.put("acks", "all");
        p.put("enable.idempotence", "true");
        p.put("delivery.timeout.ms", "3000");
        p.put("request.timeout.ms", "1000");
        p.put("max.block.ms", "50");
        p.put("linger.ms", "5");
        p.put("buffer.memory", "1048576");
        producer = new KafkaProducer<>(p);
    }

    public void created(String key, String expiresAt) {
        String value = "{\"type\":\"paste.created\",\"key\":\"" + key
                + "\",\"expires_at\":\"" + expiresAt + "\"}";
        try {
            producer.send(new ProducerRecord<>(topic, key, value), (metadata, error) -> {
                if (error != null) {
                    failures.incrementAndGet();
                    System.err.println("Kafka publish failed: " + error.getClass().getSimpleName());
                }
            });
        } catch (RuntimeException e) {
            failures.incrementAndGet();
            System.err.println("Kafka publish enqueue failed: " + e.getClass().getSimpleName());
        }
    }

    public long failures() { return failures.get(); }

    @Override public void close() { producer.close(java.time.Duration.ofSeconds(2)); }
}
