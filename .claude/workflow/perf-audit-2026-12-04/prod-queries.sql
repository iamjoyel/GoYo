-- GoYo performance audit, 2026-12-04: read-only checks for the production database.
--
-- Nothing here changes data: every statement is a SELECT, or an EXPLAIN of one.
-- Run them one at a time in the Supabase SQL editor, because it only shows the
-- last result. EXPLAIN ANALYZE runs the query to time it, so each takes as long
-- as the query itself. No result contains names, email addresses or messages.

-- 1. Table sizes and how often each is read in full.
SELECT relname AS table_name, n_live_tup AS rows_estimated,
       pg_size_pretty(pg_total_relation_size(relid)) AS total_size,
       seq_scan AS full_reads, idx_scan AS index_reads, n_dead_tup AS dead_rows
FROM pg_stat_user_tables
ORDER BY pg_total_relation_size(relid) DESC
LIMIT 25;

-- 2. The queries that have cost the most in total. Expect a category lookup with
--    a very high number of calls: that is problem P0-2.
--    (If it says the table does not exist, skip it: the extension is off.)
SELECT calls, round(total_exec_time::numeric) AS total_ms,
       round(mean_exec_time::numeric, 2) AS mean_ms, rows,
       left(regexp_replace(query, '\s+', ' ', 'g'), 160) AS query_start
FROM pg_stat_statements
WHERE query ~* '^\s*(select|insert|update|delete|with)'
ORDER BY total_exec_time DESC
LIMIT 25;

-- 3. Connections in use now, and the database's own limit (problem T-2).
SELECT coalesce(state, 'background') AS state, count(*) AS connections,
       current_setting('max_connections') AS database_limit
FROM pg_stat_activity
GROUP BY 1
ORDER BY 2 DESC;

-- 4. Indexes nothing has used since the statistics were last reset.
--    Only a list to look at: do not drop one from this alone.
SELECT relname AS table_name, indexrelname AS index_name,
       pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM pg_stat_user_indexes s
JOIN pg_index i USING (indexrelid)
WHERE s.idx_scan = 0 AND NOT i.indisunique
ORDER BY pg_relation_size(indexrelid) DESC
LIMIT 25;

-- 5. The places list itself.
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM places WHERE status = 'approved';

-- 6. One category lookup: what the server runs once per place today.
EXPLAIN (ANALYZE, BUFFERS)
SELECT c.* FROM categories c
JOIN place_categories pc ON pc.category_id = c.id
WHERE pc.place_id = (SELECT min(id) FROM places);

-- 7. All categories in one go: what it would run instead.
EXPLAIN (ANALYZE, BUFFERS)
SELECT pc.place_id, c.* FROM categories c
JOIN place_categories pc ON pc.category_id = c.id
WHERE pc.place_id IN (SELECT id FROM places WHERE status = 'approved');

-- 8. The area search used by Home and the trip planner.
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM places
WHERE latitude BETWEEN 49.6 AND 61.1 AND longitude BETWEEN -14.1 AND 2.1;

-- 9. One account's completed spots (the account with the most).
EXPLAIN (ANALYZE, BUFFERS)
SELECT v.* FROM place_visits v JOIN places p ON p.id = v.place_id
WHERE p.status <> 'rejected'
  AND v.user_id = (SELECT user_id FROM place_visits WHERE user_id IS NOT NULL
                   GROUP BY user_id ORDER BY count(*) DESC LIMIT 1);

-- 10. A month of sign-ins, for the dashboard.
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, created_at FROM login_events
WHERE created_at >= to_char(now() - interval '30 days', 'YYYY-MM-DD');
