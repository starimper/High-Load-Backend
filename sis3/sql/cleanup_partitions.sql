-- Cleanup for a time-partitioned snippets table: drop partitions that are fully expired, DELETE the expired rows of the partition that contains "now".
CREATE OR REPLACE FUNCTION public.cleanup_partitions(sch text) RETURNS TABLE(dropped int, deleted bigint)
LANGUAGE plpgsql AS $$
DECLARE r record; ub timestamptz; d int := 0; n bigint := 0; k bigint;
BEGIN
  FOR r IN SELECT c.oid::regclass AS part, pg_get_expr(c.relpartbound, c.oid) AS bound
           FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
           WHERE i.inhparent = format('%I.snippets', sch)::regclass LOOP
    ub := substring(r.bound from 'TO \(''([^'']+)''\)')::timestamptz;
    IF ub <= now() THEN
      EXECUTE format('DROP TABLE %s', r.part); d := d + 1;
    ELSIF substring(r.bound from 'FROM \(''([^'']+)''\)')::timestamptz <= now() THEN
      EXECUTE format('DELETE FROM %s WHERE expires_at <= now()', r.part); GET DIAGNOSTICS k = ROW_COUNT; n := n + k;
    END IF;
  END LOOP;
  RETURN QUERY SELECT d, n;
END $$;
