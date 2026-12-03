-- Dedicated performance fixture; does not modify production orders, stock or
-- sales history. Usage: psql -v rows=100000 -f generate_scale.sql.
\if :{?rows}
\else
\set rows 100000
\endif

TRUNCATE benchmark.order_facts;

WITH customer_map AS (
    SELECT customer_id, row_number() OVER (ORDER BY customer_id) AS row_num
    FROM customers
),
category_map AS (
    SELECT category_id, row_number() OVER (ORDER BY category_id) AS row_num
    FROM categories
),
dimensions AS (
    SELECT
        (SELECT COUNT(*) FROM customer_map) AS customer_count,
        (SELECT COUNT(*) FROM category_map) AS category_count
)
INSERT INTO benchmark.order_facts (
    benchmark_order_id,
    customer_id,
    category_id,
    order_date,
    status,
    gross_amount,
    item_count
)
SELECT
    g,
    customer_map.customer_id,
    category_map.category_id,
    DATE '2022-01-01' + ((g * 37) % 1800)::INTEGER,
    CASE g % 10
        WHEN 0 THEN 'cancelled'
        WHEN 1 THEN 'shipped'
        WHEN 2 THEN 'delivered'
        ELSE 'paid'
    END,
    (25 + ((g * 7919) % 250000))::NUMERIC(14, 2),
    (g % 12)::SMALLINT
FROM generate_series(1, :rows) AS series(g)
CROSS JOIN dimensions
JOIN customer_map
    ON customer_map.row_num = 1 + ((g * 17) % dimensions.customer_count)
JOIN category_map
    ON category_map.row_num = 1 + ((g * 7) % dimensions.category_count);

ANALYZE benchmark.order_facts;

SELECT COUNT(*) AS generated_benchmark_rows FROM benchmark.order_facts;
