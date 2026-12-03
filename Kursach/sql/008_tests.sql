BEGIN;

DO $$
DECLARE
    customer_id_value BIGINT;
    address_id_value BIGINT;
    product_id_value BIGINT;
    order_id_value BIGINT;
    original_stock INTEGER;
    caught BOOLEAN := FALSE;
BEGIN
    SELECT customer_id INTO customer_id_value
    FROM customers WHERE email = 'customer.00001@example.test';
    SELECT address_id INTO address_id_value
    FROM customer_addresses WHERE customer_id = customer_id_value AND is_default;
    SELECT product_id INTO product_id_value
    FROM products WHERE sku = 'DEMO-SKU-0080';
    SELECT available_quantity INTO original_stock
    FROM inventory WHERE product_id = product_id_value;

    IF customer_id_value IS NULL OR address_id_value IS NULL OR product_id_value IS NULL THEN
        RAISE EXCEPTION 'Seed fixtures required by database tests are missing';
    END IF;

    -- Unique constraints reject duplicate business keys.
    BEGIN
        INSERT INTO customers (first_name, last_name, email, phone)
        VALUES ('Duplicate', 'Email', 'customer.00001@example.test', '+7-900-000-00-00');
        RAISE EXCEPTION 'Expected duplicate customer email to fail';
    EXCEPTION WHEN unique_violation THEN
        RAISE NOTICE 'OK: duplicate customer email rejected';
    END;

    -- Check constraints and state-transition rules reject invalid changes.
    BEGIN
        UPDATE inventory SET available_quantity = -1 WHERE product_id = product_id_value;
        RAISE EXCEPTION 'Expected negative inventory check to fail';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'OK: negative inventory rejected';
    END;

    BEGIN
        INSERT INTO products (sku, product_name, category_id, price)
        SELECT 'TEST-INVALID-PRICE', 'Invalid price', category_id, 0
        FROM categories WHERE category_name = 'Electronics';
        RAISE EXCEPTION 'Expected non-positive product price to fail';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'OK: non-positive product price rejected';
    END;

    BEGIN
        UPDATE orders SET status = 'delivered'
        WHERE external_reference = 'seed-order-00001';
        RAISE EXCEPTION 'Expected invalid order transition to fail';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'OK: invalid order state transition rejected';
    END;

    BEGIN
        INSERT INTO order_items (order_id, product_id, quantity, unit_price)
        SELECT order_row.order_id, product.product_id, 0, product.price
        FROM orders AS order_row
        CROSS JOIN products AS product
        WHERE order_row.external_reference = 'seed-order-00001'
          AND product.sku = 'DEMO-SKU-0001';
        RAISE EXCEPTION 'Expected non-positive order quantity to fail';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'OK: non-positive order quantity rejected';
    END;

    -- Reserve the single-unit fixture and deliberately fail a second business
    -- operation. The surrounding subtransaction must restore the first reserve.
    BEGIN
        UPDATE inventory SET available_quantity = 1 WHERE product_id = product_id_value;
        order_id_value := place_order(
            customer_id_value,
            address_id_value,
            jsonb_build_array(jsonb_build_object('product_id', product_id_value, 'quantity', 1)),
            'test-atomic-success'
        );
        IF (SELECT total_amount FROM orders WHERE order_id = order_id_value) <= 0 THEN
            RAISE EXCEPTION 'Order total was not recalculated';
        END IF;

        PERFORM place_order(
            customer_id_value,
            address_id_value,
            jsonb_build_array(jsonb_build_object('product_id', product_id_value, 'quantity', 1)),
            'test-atomic-failure'
        );
        RAISE EXCEPTION 'Expected insufficient inventory to fail';
    EXCEPTION WHEN check_violation THEN
        caught := TRUE;
        RAISE NOTICE 'OK: out-of-stock order rejected atomically';
    END;

    IF NOT caught THEN
        RAISE EXCEPTION 'Insufficient inventory error was not observed';
    END IF;

    IF (SELECT available_quantity FROM inventory WHERE product_id = product_id_value) <> 1 THEN
        RAISE EXCEPTION 'Failed transaction did not roll back inventory changes';
    END IF;

    -- The successful order is also rolled back with the test transaction.
    RAISE NOTICE 'OK: order creation, inventory and totals are transactionally consistent';
END;
$$;

ROLLBACK;

DO $$
DECLARE
    total_orders BIGINT;
    expected_revenue NUMERIC(16, 2);
    customer_count BIGINT;
    view_customer_count BIGINT;
BEGIN
    SELECT COUNT(*) INTO total_orders FROM orders;

    IF total_orders < 1000 THEN
        RAISE EXCEPTION 'Expected at least 1000 order rows, found %', total_orders;
    END IF;

    SELECT COALESCE(SUM(oi.line_total), 0)::NUMERIC(16, 2)
    INTO expected_revenue
    FROM orders o
    JOIN order_items oi USING (order_id)
    WHERE o.status IN ('paid', 'shipped', 'delivered');

    IF expected_revenue <= 0 THEN
        RAISE EXCEPTION 'Expected positive completed sales revenue';
    END IF;

    SELECT COUNT(*) INTO customer_count FROM customers;
    SELECT COUNT(*) INTO view_customer_count FROM v_customer_sales_summary;
    IF customer_count <> view_customer_count THEN
        RAISE EXCEPTION 'Customer view row count differs from customer table';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM audit_log WHERE table_name = 'orders') THEN
        RAISE EXCEPTION 'Order audit records are missing';
    END IF;

    RAISE NOTICE 'OK: seed volume, revenue aggregation and audit';
END;
$$;

CALL refresh_monthly_sales();

DO $$
DECLARE
    expected_revenue NUMERIC(16, 2);
BEGIN
    SELECT COALESCE(SUM(oi.line_total), 0)::NUMERIC(16, 2)
    INTO expected_revenue
    FROM orders o
    JOIN order_items oi USING (order_id)
    WHERE o.status IN ('paid', 'shipped', 'delivered');

    IF (SELECT COALESCE(SUM(revenue), 0) FROM mv_monthly_sales) <> expected_revenue THEN
        RAISE EXCEPTION 'Materialized-view revenue differs from order lines';
    END IF;
    RAISE NOTICE 'OK: materialized-view revenue matches source orders';
END;
$$;
