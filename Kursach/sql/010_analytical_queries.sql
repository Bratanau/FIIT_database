-- 1. Order-level operational detail, including customers with no orders.
SELECT
    c.customer_id,
    c.first_name,
    c.last_name,
    o.order_id,
    o.order_date,
    o.status,
    o.total_amount,
    COUNT(oi.product_id) AS distinct_products,
    COALESCE(SUM(oi.quantity), 0) AS units
FROM customers c
LEFT JOIN orders o USING (customer_id)
LEFT JOIN order_items oi USING (order_id)
GROUP BY c.customer_id, c.first_name, c.last_name,
         o.order_id, o.order_date, o.status, o.total_amount
ORDER BY c.customer_id, o.order_date DESC NULLS LAST;

-- 2. Replenishment queue with supplier-like product/category context.
SELECT
    p.product_id,
    p.sku,
    p.product_name,
    c.category_name,
    i.available_quantity,
    i.reorder_point,
    i.reorder_point - i.available_quantity AS units_to_reorder,
    MAX(m.occurred_at) AS last_inventory_change
FROM products p
JOIN categories c USING (category_id)
JOIN inventory i USING (product_id)
LEFT JOIN inventory_movements m USING (product_id)
WHERE p.is_active
GROUP BY p.product_id, p.sku, p.product_name, c.category_name,
         i.available_quantity, i.reorder_point
HAVING i.available_quantity <= i.reorder_point
ORDER BY units_to_reorder DESC, p.product_id;

-- 3. Monthly completed-sales report with previous-month and running totals.
WITH monthly AS (
    SELECT date_trunc('month', o.order_date)::DATE AS sales_month,
           COUNT(DISTINCT o.order_id) AS order_count,
           COUNT(DISTINCT o.customer_id) AS buyer_count,
           SUM(oi.quantity) AS units_sold,
           SUM(oi.line_total)::NUMERIC(16, 2) AS revenue
    FROM orders o
    JOIN order_items oi USING (order_id)
    WHERE o.status IN ('paid', 'shipped', 'delivered')
    GROUP BY date_trunc('month', o.order_date)
),
trends AS (
    SELECT monthly.*,
           LAG(revenue) OVER (ORDER BY sales_month) AS previous_revenue,
           SUM(revenue) OVER (
               ORDER BY sales_month ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
           ) AS cumulative_revenue
    FROM monthly
)
SELECT *,
       (revenue - previous_revenue)::NUMERIC(16, 2) AS month_over_month_change
FROM trends
ORDER BY sales_month;

-- 4. Product ranking by revenue in each category, with deterministic tie breaking.
WITH revenue AS (
    SELECT p.product_id, p.sku, p.product_name, p.category_id,
           COALESCE(SUM(oi.line_total) FILTER (
               WHERE o.status IN ('paid', 'shipped', 'delivered')
           ), 0)::NUMERIC(16, 2) AS sales
    FROM products p
    LEFT JOIN order_items oi USING (product_id)
    LEFT JOIN orders o USING (order_id)
    GROUP BY p.product_id, p.sku, p.product_name, p.category_id
)
SELECT r.*, c.category_name,
       RANK() OVER (PARTITION BY r.category_id ORDER BY r.sales DESC) AS category_rank,
       ROW_NUMBER() OVER (
           PARTITION BY r.category_id ORDER BY r.sales DESC, r.product_id
       ) AS deterministic_row
FROM revenue r
JOIN categories c USING (category_id)
ORDER BY c.category_name, category_rank, deterministic_row;

-- 5. High-value buyers: aggregate and filter groups with HAVING.
SELECT c.customer_id, c.first_name, c.last_name,
       COUNT(o.order_id) AS completed_orders,
       SUM(o.total_amount)::NUMERIC(16, 2) AS order_value,
       ROUND(AVG(o.total_amount), 2) AS average_order_value,
       MAX(o.order_date) AS latest_purchase
FROM customers c
JOIN orders o USING (customer_id)
WHERE o.status IN ('paid', 'shipped', 'delivered')
GROUP BY c.customer_id, c.first_name, c.last_name
HAVING SUM(o.total_amount) >= 50000
ORDER BY order_value DESC;

-- 6. Customers with no completed purchase (NOT EXISTS).
SELECT c.customer_id, c.first_name, c.last_name, c.email, c.registered_at
FROM customers c
WHERE c.status <> 'blocked'
  AND NOT EXISTS (
      SELECT 1
      FROM orders o
      WHERE o.customer_id = c.customer_id
        AND o.status IN ('paid', 'shipped', 'delivered')
  )
ORDER BY c.registered_at, c.customer_id;

-- 7. Active products which have appeared in at least one completed order.
SELECT p.product_id, p.sku, p.product_name, p.price
FROM products p
WHERE p.is_active
  AND EXISTS (
      SELECT 1
      FROM order_items oi
      JOIN orders o USING (order_id)
      WHERE oi.product_id = p.product_id
        AND o.status IN ('paid', 'shipped', 'delivered')
  )
ORDER BY p.product_name;

-- 8. Category-level sales: multiple joins, aggregate metrics and HAVING.
SELECT c.category_id, c.category_name,
       COUNT(DISTINCT o.order_id) AS order_count,
       COUNT(DISTINCT p.product_id) AS products_sold,
       SUM(oi.quantity) AS units_sold,
       SUM(oi.line_total)::NUMERIC(16, 2) AS revenue,
       ROUND(AVG(oi.unit_price), 2) AS average_list_price
FROM categories c
JOIN products p USING (category_id)
JOIN order_items oi USING (product_id)
JOIN orders o USING (order_id)
WHERE o.status IN ('paid', 'shipped', 'delivered')
GROUP BY c.category_id, c.category_name
HAVING SUM(oi.line_total) > 10000
ORDER BY revenue DESC;

-- 9. Customer cohort report: first completed purchase and later value.
WITH completed AS (
    SELECT o.customer_id, o.order_id, o.order_date, o.total_amount
    FROM orders o
    WHERE o.status IN ('paid', 'shipped', 'delivered')
),
customer_cohorts AS (
    SELECT customer_id,
           date_trunc('month', MIN(order_date))::DATE AS cohort_month,
           COUNT(*) AS order_count,
           SUM(total_amount)::NUMERIC(16, 2) AS lifetime_sales,
           AVG(total_amount) AS average_order
    FROM completed
    GROUP BY customer_id
),
ranked AS (
    SELECT cc.*,
           RANK() OVER (PARTITION BY cohort_month ORDER BY lifetime_sales DESC) AS cohort_rank,
           SUM(lifetime_sales) OVER (PARTITION BY cohort_month) AS cohort_sales
    FROM customer_cohorts cc
)
SELECT r.*, c.first_name, c.last_name,
       ROUND(100 * r.lifetime_sales / NULLIF(r.cohort_sales, 0), 2) AS cohort_share_percent
FROM ranked r
JOIN customers c USING (customer_id)
ORDER BY cohort_month, cohort_rank, customer_id;

-- 10. CTE stock risk analysis: compare on-hand stock to recent seven-day sales pace.
WITH recent_sales AS (
    SELECT oi.product_id, SUM(oi.quantity) AS units_last_7_days
    FROM order_items oi
    JOIN orders o USING (order_id)
    WHERE o.order_date >= clock_timestamp() - INTERVAL '7 days'
      AND o.status IN ('paid', 'shipped', 'delivered')
    GROUP BY oi.product_id
),
stock_position AS (
    SELECT p.product_id, p.sku, p.product_name,
           i.available_quantity, i.reorder_point,
           COALESCE(rs.units_last_7_days, 0) AS units_last_7_days
    FROM products p
    JOIN inventory i USING (product_id)
    LEFT JOIN recent_sales rs USING (product_id)
    WHERE p.is_active
)
SELECT *,
       CASE
           WHEN units_last_7_days = 0 THEN NULL
           ELSE ROUND(available_quantity::NUMERIC / units_last_7_days, 2)
       END AS weeks_of_cover,
       CASE
           WHEN available_quantity = 0 THEN 'out_of_stock'
           WHEN available_quantity <= reorder_point THEN 'reorder_now'
           WHEN units_last_7_days > 0
                AND available_quantity < units_last_7_days THEN 'risk_of_stockout'
           ELSE 'healthy'
       END AS stock_risk
FROM stock_position
ORDER BY available_quantity, product_id;
