package kz.kbtu.pastebin.events;

import org.apache.kafka.clients.consumer.ConsumerConfig;
import org.apache.kafka.clients.consumer.KafkaConsumer;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.apache.kafka.clients.consumer.ConsumerRecords;
import org.apache.kafka.common.serialization.StringDeserializer;

import java.time.Duration;
import java.util.List;
import java.util.Properties;
import java.util.concurrent.atomic.AtomicLong;

/** Background consumer for non-critical create-event analytics; offsets commit after processing. */
public final class KafkaPasteEventConsumer implements AutoCloseable {
    private final String brokers;
    private final String topic;
    private final AtomicLong processed = new AtomicLong();
    private final AtomicLong failures = new AtomicLong();
    private volatile boolean running = true;
    private final Thread worker;

    public KafkaPasteEventConsumer(String brokers, String topic) {
        this.brokers = brokers; this.topic = topic;
        worker = new Thread(this::run, "paste-event-consumer");
        worker.setDaemon(true); worker.start();
    }

    private void run() {
        while (running) {
            Properties p = new Properties();
            p.put(ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG, brokers);
            p.put(ConsumerConfig.GROUP_ID_CONFIG, "pastebin-analytics");
            p.put(ConsumerConfig.KEY_DESERIALIZER_CLASS_CONFIG, StringDeserializer.class.getName());
            p.put(ConsumerConfig.VALUE_DESERIALIZER_CLASS_CONFIG, StringDeserializer.class.getName());
            p.put(ConsumerConfig.ENABLE_AUTO_COMMIT_CONFIG, "false");
            p.put(ConsumerConfig.AUTO_OFFSET_RESET_CONFIG, "earliest");
            try (KafkaConsumer<String, String> consumer = new KafkaConsumer<>(p)) {
                consumer.subscribe(List.of(topic));
                while (running) {
                    ConsumerRecords<String, String> records = consumer.poll(Duration.ofMillis(250));
                    for (ConsumerRecord<String, String> record : records) {
                        // The analytics worker records event volume. It does not mutate paste state.
                        if (record.value() != null && record.value().contains("paste.created")) processed.incrementAndGet();
                    }
                    if (!records.isEmpty()) consumer.commitSync(Duration.ofSeconds(1));
                }
            } catch (RuntimeException e) {
                if (running) { failures.incrementAndGet(); try { Thread.sleep(1000); } catch (InterruptedException interrupted) { Thread.currentThread().interrupt(); return; } }
            }
        }
    }

    public long processed() { return processed.get(); }
    public long failures() { return failures.get(); }

    @Override public void close() {
        running = false; worker.interrupt();
        try { worker.join(1500); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
    }
}
