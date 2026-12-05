-- Keep the idempotency update HOT where possible and vacuum recently changed
-- rows promptly. This migration is independent of the optional partitioned
-- snippets cutover.
ALTER TABLE idempotency_keys SET (
  fillfactor = 85,
  autovacuum_vacuum_scale_factor = 0.02,
  autovacuum_analyze_scale_factor = 0.02
);
