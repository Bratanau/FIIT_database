WITH product_sales AS (
    SELECT
        p.product_id,
        p.sku,
        p.product_name,
        p.category_id,
        p.price,
        (
            SUM(oi.quantity * oi.unit_price) FILTER (
                WHERE o.status IN ('paid', 'shipped', 'delivered')
            )
        )::NUMERIC(14, 2) AS revenue
    FROM products AS p
    LEFT JOIN order_items AS oi ON oi.product_id = p.product_id
    LEFT JOIN orders AS o ON o.order_id = oi.order_id
    GROUP BY p.product_id, p.sku, p.product_name, p.category_id, p.price
)
SELECT
    ps.product_id,
    ps.sku,
    ps.product_name,
    category.category_name,
    ps.price,
    ps.revenue,
    DENSE_RANK() OVER (
        PARTITION BY ps.category_id
        ORDER BY ps.revenue DESC NULLS LAST
    ) AS revenue_rank_in_category,
    COUNT(*) OVER (PARTITION BY ps.category_id) AS products_in_category,
    COUNT(ps.revenue) OVER (PARTITION BY ps.category_id) AS selling_products_in_category,
    ROUND(
        ps.revenue - AVG(ps.revenue) OVER (PARTITION BY ps.category_id),
        2
    ) AS deviation_from_category_average,
    ROUND(
        100 * ps.revenue
        / NULLIF(SUM(ps.revenue) OVER (PARTITION BY ps.category_id), 0),
        2
    ) AS revenue_share_in_category_percent
FROM product_sales AS ps
JOIN categories AS category ON category.category_id = ps.category_id
ORDER BY
    ps.category_id,
    revenue_rank_in_category,
    ps.sku;

SELECT
    o.customer_id,
    c.first_name || ' ' || c.last_name AS customer_name,
    o.order_id,
    o.order_date,
    o.status,
    ROW_NUMBER() OVER (
        PARTITION BY o.customer_id
        ORDER BY o.order_date, o.order_id
    ) AS order_number,
    LAG(o.order_date) OVER (
        PARTITION BY o.customer_id
        ORDER BY o.order_date, o.order_id
    ) AS previous_order_date,
    ROUND(
        EXTRACT(
            EPOCH FROM (
                o.order_date - LAG(o.order_date) OVER (
                    PARTITION BY o.customer_id
                    ORDER BY o.order_date, o.order_id
                )
            )
        ) / 86400.0,
        2
    ) AS days_since_previous_order
FROM orders AS o
JOIN customers AS c ON c.customer_id = o.customer_id
ORDER BY o.customer_id, o.order_date, o.order_id;


SELECT
    o.order_id,
    o.customer_id,
    c.first_name || ' ' || c.last_name AS customer_name,
    o.order_date,
    o.total_amount,
    SUM(o.total_amount) OVER (
        PARTITION BY o.customer_id
    )::NUMERIC(14, 2) AS customer_total_amount,
    ROUND(
        100 * o.total_amount
        / NULLIF(SUM(o.total_amount) OVER (PARTITION BY o.customer_id), 0),
        2
    ) AS share_in_customer_total_percent,
    SUM(o.total_amount) OVER (
        PARTITION BY o.customer_id
        ORDER BY o.order_date, o.order_id
    )::NUMERIC(14, 2) AS cumulative_customer_amount,
    SUM(o.total_amount) OVER ()::NUMERIC(14, 2) AS all_customers_total_amount,
    ROUND(
        100 * o.total_amount / NULLIF(SUM(o.total_amount) OVER (), 0),
        2
    ) AS share_in_all_sales_percent
FROM orders AS o
JOIN customers AS c ON c.customer_id = o.customer_id
WHERE o.status IN ('paid', 'shipped', 'delivered')
ORDER BY o.customer_id, o.order_date, o.order_id;
