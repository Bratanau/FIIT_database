DROP MATERIALIZED VIEW IF EXISTS mv_monthly_sales;

CREATE MATERIALIZED VIEW mv_monthly_sales AS
WITH eligible_orders AS (
    SELECT
        order_id,
        customer_id,
        order_date,
        status
    FROM orders
    WHERE status <> 'cancelled'
),
order_line_metrics AS (
    SELECT
        oi.order_id,
        SUM(oi.quantity) AS units_sold,
        SUM(oi.quantity * oi.unit_price)::NUMERIC(14, 2) AS item_revenue,
        COUNT(*) AS line_count
    FROM order_items AS oi
    GROUP BY oi.order_id
),
order_metrics AS (
    SELECT
        eo.order_id,
        eo.customer_id,
        eo.order_date,
        eo.status,
        COALESCE(olm.units_sold, 0) AS units_sold,
        COALESCE(olm.item_revenue, 0)::NUMERIC(14, 2) AS item_revenue,
        COALESCE(olm.line_count, 0) AS line_count
    FROM eligible_orders AS eo
    LEFT JOIN order_line_metrics AS olm ON olm.order_id = eo.order_id
),
monthly AS (
    SELECT
        DATE_TRUNC('month', om.order_date)::DATE AS sales_month,
        COUNT(*) AS order_count,
        COUNT(DISTINCT om.customer_id) AS customer_count,
        SUM(om.units_sold) AS units_sold,
        SUM(om.item_revenue)::NUMERIC(14, 2) AS revenue,
        ROUND(AVG(om.item_revenue), 2) AS average_revenue_per_order,
        SUM(om.line_count) AS order_line_count
    FROM order_metrics AS om
    GROUP BY DATE_TRUNC('month', om.order_date)
),
with_comparison AS (
    SELECT
        m.*,
        LAG(m.revenue) OVER (ORDER BY m.sales_month) AS previous_month_revenue
    FROM monthly AS m
)
SELECT
    sales_month,
    order_count,
    customer_count,
    units_sold,
    order_line_count,
    revenue,
    average_revenue_per_order,
    previous_month_revenue,
    (revenue - previous_month_revenue)::NUMERIC(14, 2) AS revenue_change,
    ROUND(
        100 * (revenue - previous_month_revenue)
        / NULLIF(previous_month_revenue, 0),
        2
    ) AS revenue_change_percent
FROM with_comparison;

CREATE UNIQUE INDEX mv_monthly_sales_month_idx
    ON mv_monthly_sales (sales_month);

COMMENT ON MATERIALIZED VIEW mv_monthly_sales IS
    'Ежемесячная статистика продаж интернет-магазина; обновляется раз в сутки';


SELECT
    sales_month,
    order_count,
    customer_count,
    units_sold,
    revenue,
    average_revenue_per_order,
    revenue_change,
    revenue_change_percent
FROM mv_monthly_sales
ORDER BY sales_month;
