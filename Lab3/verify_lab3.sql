DO $$
DECLARE
    total_products INT;
    ranked_products INT;
    bad_groups INT;
    bad_ties INT;
BEGIN
    SELECT COUNT(*) INTO total_products FROM products;

    WITH product_sales AS (
        SELECT
            p.product_id,
            p.category_id,
            (
                SUM(oi.quantity * oi.unit_price) FILTER (
                    WHERE o.status IN ('paid', 'shipped', 'delivered')
                )
            )::NUMERIC(14, 2) AS revenue
        FROM products AS p
        LEFT JOIN order_items AS oi ON oi.product_id = p.product_id
        LEFT JOIN orders AS o ON o.order_id = oi.order_id
        GROUP BY p.product_id, p.category_id
    ),
    ranked AS (
        SELECT
            product_id,
            category_id,
            revenue,
            DENSE_RANK() OVER (
                PARTITION BY category_id
                ORDER BY revenue DESC NULLS LAST
            ) AS revenue_rank
        FROM product_sales
    ),
    groups AS (
        SELECT
            category_id,
            MAX(revenue_rank) AS max_rank,
            COUNT(DISTINCT revenue) AS distinct_revenues,
            COUNT(*) AS products_count,
            COUNT(revenue) AS selling_count
        FROM ranked
        GROUP BY category_id
    ),
    ties AS (
        SELECT
            category_id,
            revenue,
            COUNT(DISTINCT revenue_rank) AS rank_count
        FROM ranked
        GROUP BY category_id, revenue
    )
    SELECT
        (SELECT COUNT(*) FROM ranked),
        (
            SELECT COUNT(*)
            FROM groups
            WHERE max_rank <> distinct_revenues
                + CASE WHEN products_count > selling_count THEN 1 ELSE 0 END
        ),
        (SELECT COUNT(*) FROM ties WHERE rank_count > 1)
    INTO ranked_products, bad_groups, bad_ties;

    IF total_products <> ranked_products THEN
        RAISE EXCEPTION
            'FAIL 1.1: products lost in ranking: % of %',
            ranked_products, total_products;
    END IF;

    IF bad_groups > 0 THEN
        RAISE EXCEPTION
            'FAIL 1.1: % categories have gaps in DENSE_RANK', bad_groups;
    END IF;

    IF bad_ties > 0 THEN
        RAISE EXCEPTION
            'FAIL 1.1: % revenue ties received different ranks', bad_ties;
    END IF;

    RAISE NOTICE 'OK 1.1: ranks are dense, ties share a rank, all products included';
END $$;

BEGIN;

INSERT INTO products (sku, product_name, category_id, price, stock_quantity, is_active)
VALUES
    ('LAB3-NO-SALES-A', 'Lab3 Product Without Sales A', 4, 1000.00, 5, TRUE),
    ('LAB3-NO-SALES-B', 'Lab3 Product Without Sales B', 4, 1000.00, 5, TRUE);

CREATE TEMP VIEW lab3_ranked_products AS
WITH product_sales AS (
    SELECT
        p.product_id,
        p.sku,
        p.product_name,
        p.category_id,
        (
            SUM(oi.quantity * oi.unit_price) FILTER (
                WHERE o.status IN ('paid', 'shipped', 'delivered')
            )
        )::NUMERIC(14, 2) AS revenue
    FROM products AS p
    LEFT JOIN order_items AS oi ON oi.product_id = p.product_id
    LEFT JOIN orders AS o ON o.order_id = oi.order_id
    GROUP BY p.product_id, p.sku, p.product_name, p.category_id
)
SELECT
    product_id,
    sku,
    product_name,
    category_id,
    revenue,
    DENSE_RANK() OVER (
        PARTITION BY category_id
        ORDER BY revenue DESC NULLS LAST
    ) AS revenue_rank
FROM product_sales;

SELECT sku, category_id, revenue, revenue_rank
FROM lab3_ranked_products
WHERE sku LIKE 'LAB3-%'
ORDER BY category_id, revenue_rank, sku;

DO $$
DECLARE
    row_count INT;
    null_revenues INT;
    distinct_ranks INT;
BEGIN
    SELECT
        COUNT(*),
        COUNT(*) FILTER (WHERE revenue IS NULL),
        COUNT(DISTINCT revenue_rank)
    INTO row_count, null_revenues, distinct_ranks
    FROM lab3_ranked_products
    WHERE sku IN ('LAB3-NO-SALES-A', 'LAB3-NO-SALES-B');

    IF row_count <> 2 THEN
        RAISE EXCEPTION
            'FAIL 1.1: products without sales lost (% rows)', row_count;
    END IF;

    IF null_revenues <> 2 THEN
        RAISE EXCEPTION
            'FAIL 1.1: products without sales must have NULL revenue';
    END IF;

    IF distinct_ranks <> 1 THEN
        RAISE EXCEPTION
            'FAIL 1.1: products without sales must share one rank';
    END IF;

    RAISE NOTICE 'OK 1.1: products without sales included and share the last rank';
END $$;

DROP VIEW lab3_ranked_products;

ROLLBACK;

DO $$
DECLARE
    order_rows INT;
    null_previous INT;
    customers_with_orders INT;
    bad_previous INT;
    bad_intervals INT;
BEGIN
    WITH seq AS (
        SELECT
            o.order_id,
            o.customer_id,
            o.order_date,
            LAG(o.order_date) OVER (
                PARTITION BY o.customer_id
                ORDER BY o.order_date, o.order_id
            ) AS previous_order_date
        FROM orders AS o
    )
    SELECT
        COUNT(*),
        COUNT(*) FILTER (WHERE previous_order_date IS NULL)
    INTO order_rows, null_previous
    FROM seq;

    SELECT COUNT(DISTINCT customer_id) INTO customers_with_orders FROM orders;

    IF order_rows <> (SELECT COUNT(*) FROM orders) THEN
        RAISE EXCEPTION 'FAIL 1.2: orders lost in sequence query';
    END IF;

    IF null_previous <> customers_with_orders THEN
        RAISE EXCEPTION
            'FAIL 1.2: first order of each customer must have NULL previous date (% vs %)',
            null_previous, customers_with_orders;
    END IF;

    WITH seq AS (
        SELECT
            o.order_id,
            o.customer_id,
            o.order_date,
            LAG(o.order_date) OVER (
                PARTITION BY o.customer_id
                ORDER BY o.order_date, o.order_id
            ) AS previous_order_date
        FROM orders AS o
    ),
    expected AS (
        SELECT
            o.order_id,
            (
                SELECT MAX(earlier.order_date)
                FROM orders AS earlier
                WHERE earlier.customer_id = o.customer_id
                  AND (earlier.order_date, earlier.order_id)
                      < (o.order_date, o.order_id)
            ) AS expected_previous_date
        FROM orders AS o
    )
    SELECT COUNT(*) INTO bad_previous
    FROM seq
    JOIN expected USING (order_id)
    WHERE seq.previous_order_date IS DISTINCT FROM expected.expected_previous_date;

    IF bad_previous > 0 THEN
        RAISE EXCEPTION
            'FAIL 1.2: % rows have wrong previous order date', bad_previous;
    END IF;

    WITH seq AS (
        SELECT
            o.order_date - LAG(o.order_date) OVER (
                PARTITION BY o.customer_id
                ORDER BY o.order_date, o.order_id
            ) AS order_interval
        FROM orders AS o
    )
    SELECT COUNT(*) INTO bad_intervals
    FROM seq
    WHERE order_interval < INTERVAL '0';

    IF bad_intervals > 0 THEN
        RAISE EXCEPTION
            'FAIL 1.2: % negative intervals detected', bad_intervals;
    END IF;

    RAISE NOTICE 'OK 1.2: intervals are correct, first orders included';
END $$;


DO $$
DECLARE
    detail_rows INT;
    eligible_orders INT;
    bad_customer_totals INT;
    bad_share_sums INT;
BEGIN
    SELECT COUNT(*) INTO eligible_orders
    FROM orders
    WHERE status IN ('paid', 'shipped', 'delivered');

    WITH per_order AS (
        SELECT
            o.order_id,
            o.customer_id,
            o.total_amount,
            SUM(o.total_amount) OVER (PARTITION BY o.customer_id) AS customer_total
        FROM orders AS o
        WHERE o.status IN ('paid', 'shipped', 'delivered')
    )
    SELECT COUNT(*) INTO detail_rows FROM per_order;

    IF detail_rows <> eligible_orders THEN
        RAISE EXCEPTION
            'FAIL 1.3: detail rows lost (% of %)', detail_rows, eligible_orders;
    END IF;

    WITH per_order AS (
        SELECT
            o.order_id,
            o.customer_id,
            o.total_amount,
            SUM(o.total_amount) OVER (PARTITION BY o.customer_id) AS customer_total
        FROM orders AS o
        WHERE o.status IN ('paid', 'shipped', 'delivered')
    ),
    per_customer AS (
        SELECT
            customer_id,
            SUM(total_amount) AS actual_total,
            MAX(customer_total) AS reported_total
        FROM per_order
        GROUP BY customer_id
    )
    SELECT COUNT(*) INTO bad_customer_totals
    FROM per_customer
    WHERE reported_total <> actual_total;

    IF bad_customer_totals > 0 THEN
        RAISE EXCEPTION
            'FAIL 1.3: % customers have wrong total amount', bad_customer_totals;
    END IF;

    WITH per_order AS (
        SELECT
            o.customer_id,
            o.total_amount,
            SUM(o.total_amount) OVER (PARTITION BY o.customer_id) AS customer_total
        FROM orders AS o
        WHERE o.status IN ('paid', 'shipped', 'delivered')
    ),
    shares AS (
        SELECT
            customer_id,
            SUM(100 * total_amount / NULLIF(customer_total, 0)) AS share_sum
        FROM per_order
        GROUP BY customer_id
    )
    SELECT COUNT(*) INTO bad_share_sums
    FROM shares
    WHERE share_sum IS NOT NULL
      AND ABS(share_sum - 100) > 0.5;

    IF bad_share_sums > 0 THEN
        RAISE EXCEPTION
            'FAIL 1.3: % customers have shares not summing to 100%%', bad_share_sums;
    END IF;

    RAISE NOTICE 'OK 1.3: every order kept, customer totals and shares are correct';
END $$;

DO $$
DECLARE
    view_rows INT;
    item_rows INT;
BEGIN
    SELECT COUNT(*) INTO view_rows FROM v_order_details;
    SELECT COUNT(*) INTO item_rows FROM order_items;

    IF view_rows <> item_rows THEN
        RAISE EXCEPTION
            'FAIL 2.1: view rows (%) differ from order_items (%)',
            view_rows, item_rows;
    END IF;

    RAISE NOTICE 'OK 2.1: v_order_details returns one row per order item';
END $$;

BEGIN;

DO $$
DECLARE
    rows_before INT;
    rows_after INT;
BEGIN
    SELECT COUNT(*) INTO rows_before FROM v_order_details;

    WITH new_order AS (
        INSERT INTO orders (customer_id, order_date, status, shipping_address, total_amount)
        VALUES (
            (SELECT MIN(customer_id) FROM customers),
            CURRENT_TIMESTAMP,
            'paid',
            'Verification address',
            700.00
        )
        RETURNING order_id
    )
    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    SELECT new_order.order_id, MIN(p.product_id), 1, 700.00
    FROM new_order
    CROSS JOIN products AS p
    GROUP BY new_order.order_id;

    SELECT COUNT(*) INTO rows_after FROM v_order_details;

    IF rows_after <> rows_before + 1 THEN
        RAISE EXCEPTION
            'FAIL 2.1: view did not reflect inserted data (% -> %)',
            rows_before, rows_after;
    END IF;

    RAISE NOTICE 'OK 2.1: view reflects source data changes (% -> %)',
        rows_before, rows_after;
END $$;

ROLLBACK;


DO $$
DECLARE
    view_rows INT;
    customer_rows INT;
    bad_revenue INT;
BEGIN
    SELECT COUNT(*) INTO view_rows FROM v_customer_sales_summary;
    SELECT COUNT(*) INTO customer_rows FROM customers;

    IF view_rows <> customer_rows THEN
        RAISE EXCEPTION
            'FAIL 2.2: view rows (%) differ from customers (%)',
            view_rows, customer_rows;
    END IF;

    WITH actual AS (
        SELECT
            c.customer_id,
            COALESCE(SUM(o.total_amount), 0) AS actual_revenue
        FROM customers AS c
        LEFT JOIN orders AS o
            ON o.customer_id = c.customer_id
           AND o.status IN ('paid', 'shipped', 'delivered')
        GROUP BY c.customer_id
    )
    SELECT COUNT(*) INTO bad_revenue
    FROM v_customer_sales_summary AS summary
    JOIN actual USING (customer_id)
    WHERE summary.total_revenue <> actual.actual_revenue;

    IF bad_revenue > 0 THEN
        RAISE EXCEPTION
            'FAIL 2.2: % customers have wrong revenue in view', bad_revenue;
    END IF;

    RAISE NOTICE 'OK 2.2: v_customer_sales_summary aggregates revenue correctly';
END $$;


DO $$
DECLARE
    bad_statuses INT;
BEGIN
    SELECT COUNT(*) INTO bad_statuses
    FROM v_active_orders
    WHERE status NOT IN ('paid', 'shipped', 'delivered');

    IF bad_statuses > 0 THEN
        RAISE EXCEPTION
            'FAIL 2.3: view exposes % orders with filtered-out statuses', bad_statuses;
    END IF;

    RAISE NOTICE 'OK 2.3: v_active_orders exposes only working statuses';
END $$;

DO $$
BEGIN
    UPDATE v_active_orders
    SET status = 'cancelled'
    WHERE order_id = (SELECT MIN(order_id) FROM v_active_orders);

    RAISE EXCEPTION
        'FAIL 2.3: WITH CHECK OPTION must reject status change to cancelled';
EXCEPTION
    WHEN SQLSTATE '44000' THEN
        RAISE NOTICE 'OK 2.3: violating update rejected by WITH CHECK OPTION';
END $$;


DO $$
DECLARE
    matview_months INT;
    expected_months INT;
    matview_revenue NUMERIC;
    expected_revenue NUMERIC;
BEGIN
    SELECT COUNT(*) INTO matview_months FROM mv_monthly_sales;

    SELECT COUNT(DISTINCT DATE_TRUNC('month', o.order_date))
    INTO expected_months
    FROM orders AS o
    WHERE o.status <> 'cancelled';

    IF matview_months <> expected_months THEN
        RAISE EXCEPTION
            'FAIL 3: materialized view has % months, expected %',
            matview_months, expected_months;
    END IF;

    SELECT COALESCE(SUM(revenue), 0) INTO matview_revenue FROM mv_monthly_sales;

    SELECT COALESCE(SUM(oi.quantity * oi.unit_price), 0)
    INTO expected_revenue
    FROM order_items AS oi
    JOIN orders AS o ON o.order_id = oi.order_id
    WHERE o.status <> 'cancelled';

    IF matview_revenue <> expected_revenue THEN
        RAISE EXCEPTION
            'FAIL 3: materialized view revenue % differs from expected %',
            matview_revenue, expected_revenue;
    END IF;

    RAISE NOTICE 'OK 3: mv_monthly_sales matches source data (%; % months)',
        matview_revenue, matview_months;
END $$;
