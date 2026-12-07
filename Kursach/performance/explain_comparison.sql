-- Run after generate_scale.sql. Captures actual plans before and after the
-- indexes and leaves the optimized indexes in place for subsequent analysis.
\timing on

DROP INDEX IF EXISTS benchmark.benchmark_facts_date_customer_idx;
DROP INDEX IF EXISTS benchmark.benchmark_facts_date_idx;
DROP INDEX IF EXISTS benchmark.benchmark_facts_customer_date_idx;
DROP INDEX IF EXISTS benchmark.benchmark_facts_category_status_idx;
ANALYZE benchmark.order_facts;

SELECT 'BEFORE: monthly sales for a date range' AS measurement;
EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT date_trunc('month', order_date)::DATE AS sales_month,
       COUNT(*) AS order_count,
       SUM(gross_amount) AS revenue
FROM benchmark.order_facts
WHERE order_date >= DATE '2025-01-01'
  AND order_date < DATE '2026-01-01'
  AND status <> 'cancelled'
GROUP BY date_trunc('month', order_date)
ORDER BY sales_month;

SELECT 'BEFORE: customer history lookup' AS measurement;
EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT benchmark_order_id, order_date, status, gross_amount
FROM benchmark.order_facts
WHERE customer_id = 417
  AND order_date >= DATE '2025-01-01'
ORDER BY order_date DESC
LIMIT 50;

SELECT 'BEFORE: category/status dashboard' AS measurement;
EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT category_id, COUNT(*) AS order_count,
       SUM(gross_amount) AS gross_revenue,
       SUM(item_count) AS item_count
FROM benchmark.order_facts
WHERE status IN ('paid', 'shipped', 'delivered')
GROUP BY category_id
HAVING SUM(gross_amount) > 1000000;

\ir ../sql/009_benchmark_schema.sql
ANALYZE benchmark.order_facts;

SELECT 'AFTER: monthly sales for a date range' AS measurement;
EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT date_trunc('month', order_date)::DATE AS sales_month,
       COUNT(*) AS order_count,
       SUM(gross_amount) AS revenue
FROM benchmark.order_facts
WHERE order_date >= DATE '2025-01-01'
  AND order_date < DATE '2026-01-01'
  AND status <> 'cancelled'
GROUP BY date_trunc('month', order_date)
ORDER BY sales_month;

SELECT 'AFTER: customer history lookup' AS measurement;
EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT benchmark_order_id, order_date, status, gross_amount
FROM benchmark.order_facts
WHERE customer_id = 417
  AND order_date >= DATE '2025-01-01'
ORDER BY order_date DESC
LIMIT 50;

SELECT 'AFTER: category/status dashboard' AS measurement;
EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT category_id, COUNT(*) AS order_count,
       SUM(gross_amount) AS gross_revenue,
       SUM(item_count) AS item_count
FROM benchmark.order_facts
WHERE status IN ('paid', 'shipped', 'delivered')
GROUP BY category_id
HAVING SUM(gross_amount) > 1000000;
