CREATE OR REPLACE VIEW v_order_details AS
SELECT
    o.order_id,
    o.order_date,
    o.status AS order_status,
    o.shipping_address,
    c.customer_id,
    c.first_name || ' ' || c.last_name AS customer_name,
    c.email AS customer_email,
    c.status AS customer_status,
    p.product_id,
    p.sku,
    p.product_name,
    COALESCE(category.category_name, '(без категории)') AS category_name,
    oi.quantity,
    oi.unit_price,
    (oi.quantity * oi.unit_price)::NUMERIC(14, 2) AS line_amount
FROM orders AS o
JOIN customers AS c ON c.customer_id = o.customer_id
JOIN order_items AS oi ON oi.order_id = o.order_id
JOIN products AS p ON p.product_id = oi.product_id
LEFT JOIN categories AS category ON category.category_id = p.category_id;

COMMENT ON VIEW v_order_details IS
    'Оперативный список заказов с детализацией по позициям';

BEGIN;

SELECT COUNT(*) AS view_rows_before FROM v_order_details;

WITH new_order AS (
    INSERT INTO orders (customer_id, order_date, status, shipping_address, total_amount)
    VALUES (
        (SELECT MIN(customer_id) FROM customers),
        CURRENT_TIMESTAMP,
        'paid',
        'View demo address',
        1000.00
    )
    RETURNING order_id
)
INSERT INTO order_items (order_id, product_id, quantity, unit_price)
SELECT new_order.order_id, MIN(p.product_id), 1, 1000.00
FROM new_order
CROSS JOIN products AS p
GROUP BY new_order.order_id;

SELECT COUNT(*) AS view_rows_after FROM v_order_details;

ROLLBACK;


CREATE OR REPLACE VIEW v_customer_sales_summary AS
SELECT
    c.customer_id,
    c.first_name,
    c.last_name,
    c.email,
    c.status AS customer_status,
    COUNT(o.order_id) AS paid_order_count,
    COALESCE(SUM(o.total_amount), 0)::NUMERIC(14, 2) AS total_revenue,
    ROUND(AVG(o.total_amount), 2) AS average_order_amount,
    MIN(o.order_date) AS first_order_date,
    MAX(o.order_date) AS last_order_date
FROM customers AS c
LEFT JOIN orders AS o
    ON o.customer_id = c.customer_id
   AND o.status IN ('paid', 'shipped', 'delivered')
GROUP BY c.customer_id, c.first_name, c.last_name, c.email, c.status;

COMMENT ON VIEW v_customer_sales_summary IS
    'Сводная статистика оплаченных заказов по покупателям';

SELECT
    summary.customer_id,
    summary.first_name,
    summary.last_name,
    summary.paid_order_count,
    summary.total_revenue,
    summary.average_order_amount,
    RANK() OVER (ORDER BY summary.total_revenue DESC) AS revenue_rank,
    ROUND(
        100 * summary.total_revenue
        / NULLIF(SUM(summary.total_revenue) OVER (), 0),
        2
    ) AS revenue_share_percent
FROM v_customer_sales_summary AS summary
WHERE summary.paid_order_count >= 2
ORDER BY summary.total_revenue DESC, summary.customer_id;


CREATE OR REPLACE VIEW v_active_orders AS
SELECT
    order_id,
    customer_id,
    order_date,
    status,
    shipping_address,
    total_amount
FROM orders
WHERE status IN ('paid', 'shipped', 'delivered')
WITH CHECK OPTION;

COMMENT ON VIEW v_active_orders IS
    'Заказы, находящиеся в работе; защищено WITH CHECK OPTION';

BEGIN;

UPDATE v_active_orders
SET status = 'shipped'
WHERE order_id = (SELECT MIN(order_id) FROM v_active_orders);

SELECT order_id, status
FROM v_active_orders
WHERE order_id = (SELECT MIN(order_id) FROM v_active_orders);

ROLLBACK;

DO $$
BEGIN
    UPDATE v_active_orders
    SET status = 'cancelled'
    WHERE order_id = (SELECT MIN(order_id) FROM v_active_orders);

    RAISE EXCEPTION
        'FAIL: WITH CHECK OPTION must reject status change to cancelled';
EXCEPTION
    WHEN SQLSTATE '44000' THEN
        RAISE NOTICE
            'OK: v_active_orders rejected status change to cancelled (with check option)';
END $$;

DO $$
BEGIN
    INSERT INTO v_active_orders (
        customer_id,
        order_date,
        status,
        shipping_address,
        total_amount
    )
    VALUES (
        (SELECT MIN(customer_id) FROM customers),
        CURRENT_TIMESTAMP,
        'created',
        'Rejected insert address',
        100.00
    );

    RAISE EXCEPTION
        'FAIL: WITH CHECK OPTION must reject inserting status created';
EXCEPTION
    WHEN SQLSTATE '44000' THEN
        RAISE NOTICE
            'OK: v_active_orders rejected insert with status created (with check option)';
END $$;
