CREATE OR REPLACE VIEW v_order_details AS
SELECT
    o.order_id,
    o.order_date,
    o.status AS order_status,
    o.total_amount,
    o.shipping_address,
    c.customer_id,
    c.first_name || ' ' || c.last_name AS customer_name,
    c.email,
    oi.product_id,
    p.sku,
    p.product_name,
    category.category_name,
    oi.quantity,
    oi.unit_price,
    oi.discount_percent,
    oi.line_total
FROM orders AS o
JOIN customers AS c ON c.customer_id = o.customer_id
LEFT JOIN order_items AS oi ON oi.order_id = o.order_id
LEFT JOIN products AS p ON p.product_id = oi.product_id
LEFT JOIN categories AS category ON category.category_id = p.category_id;

CREATE OR REPLACE VIEW v_customer_sales_summary AS
SELECT
    c.customer_id,
    c.first_name,
    c.last_name,
    c.email,
    COUNT(o.order_id) FILTER (
        WHERE o.status IN ('paid', 'shipped', 'delivered')
    ) AS completed_order_count,
    COALESCE(SUM(o.total_amount) FILTER (
        WHERE o.status IN ('paid', 'shipped', 'delivered')
    ), 0)::NUMERIC(14, 2) AS lifetime_sales,
    ROUND(AVG(o.total_amount) FILTER (
        WHERE o.status IN ('paid', 'shipped', 'delivered')
    ), 2) AS average_completed_order,
    MAX(o.order_date) FILTER (
        WHERE o.status IN ('paid', 'shipped', 'delivered')
    ) AS last_completed_order
FROM customers AS c
LEFT JOIN orders AS o ON o.customer_id = c.customer_id
GROUP BY c.customer_id, c.first_name, c.last_name, c.email;

CREATE MATERIALIZED VIEW mv_monthly_sales AS
WITH order_revenue AS (
    SELECT
        o.order_id,
        o.customer_id,
        o.order_date,
        COALESCE(SUM(oi.line_total), 0)::NUMERIC(14, 2) AS revenue,
        COALESCE(SUM(oi.quantity), 0)::BIGINT AS units_sold
    FROM orders AS o
    LEFT JOIN order_items AS oi ON oi.order_id = o.order_id
    WHERE o.status IN ('paid', 'shipped', 'delivered')
    GROUP BY o.order_id, o.customer_id, o.order_date
),
monthly AS (
    SELECT
        date_trunc('month', order_date)::DATE AS sales_month,
        COUNT(*) AS order_count,
        COUNT(DISTINCT customer_id) AS customer_count,
        SUM(units_sold) AS units_sold,
        SUM(revenue)::NUMERIC(16, 2) AS revenue,
        ROUND(AVG(revenue), 2) AS average_order_value
    FROM order_revenue
    GROUP BY date_trunc('month', order_date)
)
SELECT
    monthly.*,
    LAG(revenue) OVER (ORDER BY sales_month) AS previous_month_revenue,
    (revenue - LAG(revenue) OVER (ORDER BY sales_month))::NUMERIC(16, 2) AS revenue_change
FROM monthly;

CREATE UNIQUE INDEX mv_monthly_sales_month_uq
    ON mv_monthly_sales (sales_month);

COMMENT ON MATERIALIZED VIEW mv_monthly_sales IS
    'Monthly completed-order sales summary; refresh concurrently after ETL or on schedule.';

CREATE OR REPLACE PROCEDURE refresh_monthly_sales()
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    REFRESH MATERIALIZED VIEW CONCURRENTLY mv_monthly_sales;
END;
$$;
