CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.updated_at := clock_timestamp();
    RETURN NEW;
END;
$$;

CREATE TRIGGER customers_set_updated_at
BEFORE UPDATE ON customers
FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TRIGGER products_set_updated_at
BEFORE UPDATE ON products
FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TRIGGER orders_set_updated_at
BEFORE UPDATE ON orders
FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE OR REPLACE FUNCTION audit_row_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    old_row JSONB;
    new_row JSONB;
    row_key TEXT;
BEGIN
    IF TG_OP <> 'INSERT' THEN
        old_row := to_jsonb(OLD);
    END IF;
    IF TG_OP <> 'DELETE' THEN
        new_row := to_jsonb(NEW);
    END IF;

    row_key := COALESCE(
        new_row ->> TG_ARGV[0],
        old_row ->> TG_ARGV[0]
    );

    INSERT INTO audit_log (
        table_name, record_key, operation, old_data, new_data
    )
    VALUES (
        TG_TABLE_NAME,
        row_key,
        substr(TG_OP, 1, 1),
        old_row,
        new_row
    );

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER customers_audit
AFTER INSERT OR UPDATE OR DELETE ON customers
FOR EACH ROW EXECUTE FUNCTION audit_row_change('customer_id');

CREATE TRIGGER orders_audit
AFTER INSERT OR UPDATE OR DELETE ON orders
FOR EACH ROW EXECUTE FUNCTION audit_row_change('order_id');

CREATE TRIGGER products_audit
AFTER INSERT OR UPDATE OR DELETE ON products
FOR EACH ROW EXECUTE FUNCTION audit_row_change('product_id');

CREATE OR REPLACE FUNCTION validate_order_status_transition()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.status = OLD.status THEN
        RETURN NEW;
    END IF;

    IF NOT (
        (OLD.status = 'created' AND NEW.status IN ('paid', 'cancelled'))
        OR (OLD.status = 'paid' AND NEW.status IN ('shipped', 'cancelled'))
        OR (OLD.status = 'shipped' AND NEW.status = 'delivered')
    ) THEN
        RAISE EXCEPTION 'Invalid order status transition: % -> %',
            OLD.status, NEW.status
            USING ERRCODE = '23514',
                  CONSTRAINT = 'orders_status_transition_chk';
    END IF;

    IF NEW.status = 'paid' AND NOT EXISTS (
        SELECT 1 FROM payments
        WHERE order_id = NEW.order_id AND status = 'captured'
    ) THEN
        RAISE EXCEPTION 'An order cannot be paid without a captured payment'
            USING ERRCODE = '23514',
                  CONSTRAINT = 'orders_paid_requires_payment_chk';
    END IF;

    IF NEW.status = 'shipped' AND NOT EXISTS (
        SELECT 1 FROM shipments
        WHERE order_id = NEW.order_id AND status = 'in_transit'
    ) THEN
        RAISE EXCEPTION 'An order cannot be shipped without an in-transit shipment'
            USING ERRCODE = '23514',
                  CONSTRAINT = 'orders_shipped_requires_shipment_chk';
    END IF;

    IF NEW.status = 'delivered' AND NOT EXISTS (
        SELECT 1 FROM shipments
        WHERE order_id = NEW.order_id
          AND status = 'delivered'
          AND delivered_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'An order cannot be delivered without a delivered shipment'
            USING ERRCODE = '23514',
                  CONSTRAINT = 'orders_delivered_requires_shipment_chk';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER orders_status_transition
BEFORE UPDATE OF status ON orders
FOR EACH ROW EXECUTE FUNCTION validate_order_status_transition();

CREATE OR REPLACE FUNCTION reserve_stock_for_order_item()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    changed_rows INTEGER;
    current_price NUMERIC(12, 2);
    current_discount NUMERIC(5, 2);
BEGIN
    SELECT price, discount_percent
    INTO current_price, current_discount
    FROM products
    WHERE product_id = NEW.product_id
      AND is_active;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product % does not exist or is inactive', NEW.product_id
            USING ERRCODE = '23514',
                  CONSTRAINT = 'order_items_product_active_chk';
    END IF;

    UPDATE inventory
    SET available_quantity = available_quantity - NEW.quantity,
        updated_at = clock_timestamp()
    WHERE product_id = NEW.product_id
      AND available_quantity >= NEW.quantity;

    GET DIAGNOSTICS changed_rows = ROW_COUNT;
    IF changed_rows <> 1 THEN
        RAISE EXCEPTION 'Insufficient inventory for product % (requested %)',
            NEW.product_id, NEW.quantity
            USING ERRCODE = '23514',
                  CONSTRAINT = 'inventory_sufficient_for_order_chk';
    END IF;

    NEW.unit_price := current_price;
    NEW.discount_percent := current_discount;
    RETURN NEW;
END;
$$;

CREATE TRIGGER order_items_reserve_stock
BEFORE INSERT ON order_items
FOR EACH ROW EXECUTE FUNCTION reserve_stock_for_order_item();

CREATE OR REPLACE FUNCTION prevent_order_item_rewrite()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    RAISE EXCEPTION 'Order lines are immutable; cancel the order and create a replacement'
        USING ERRCODE = '23514',
              CONSTRAINT = 'order_items_immutable_chk';
END;
$$;

CREATE TRIGGER order_items_immutable
BEFORE UPDATE OR DELETE ON order_items
FOR EACH ROW EXECUTE FUNCTION prevent_order_item_rewrite();

CREATE OR REPLACE FUNCTION log_order_reservation()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO inventory_movements (
        product_id, order_id, movement_type, quantity_delta, details
    )
    VALUES (
        NEW.product_id,
        NEW.order_id,
        'order_reserved',
        -NEW.quantity,
        jsonb_build_object('unit_price', NEW.unit_price, 'quantity', NEW.quantity)
    );
    RETURN NEW;
END;
$$;

CREATE TRIGGER order_items_log_reservation
AFTER INSERT ON order_items
FOR EACH ROW EXECUTE FUNCTION log_order_reservation();

CREATE OR REPLACE FUNCTION recalculate_order_total()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    target_order_id BIGINT;
BEGIN
    target_order_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.order_id ELSE NEW.order_id END;

    UPDATE orders
    SET total_amount = COALESCE(
        (SELECT SUM(line_total) FROM order_items WHERE order_id = target_order_id),
        0
    )
    WHERE order_id = target_order_id;

    IF TG_OP = 'UPDATE' AND NEW.order_id <> OLD.order_id THEN
        UPDATE orders
        SET total_amount = COALESCE(
            (SELECT SUM(line_total) FROM order_items WHERE order_id = OLD.order_id),
            0
        )
        WHERE order_id = OLD.order_id;
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER order_items_recalculate_total
AFTER INSERT OR UPDATE OR DELETE ON order_items
FOR EACH ROW EXECUTE FUNCTION recalculate_order_total();

CREATE OR REPLACE FUNCTION place_order(
    p_customer_id BIGINT,
    p_address_id BIGINT,
    p_items JSONB,
    p_external_reference VARCHAR DEFAULT NULL,
    p_order_date TIMESTAMPTZ DEFAULT clock_timestamp()
)
RETURNS BIGINT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    new_order_id BIGINT;
    line RECORD;
    order_address TEXT;
    item_count INTEGER;
    distinct_product_count INTEGER;
BEGIN
    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array'
       OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Order must contain at least one item'
            USING ERRCODE = '22023';
    END IF;

    IF jsonb_array_length(p_items) > 100 THEN
        RAISE EXCEPTION 'An order cannot contain more than 100 distinct products'
            USING ERRCODE = '22023';
    END IF;

    IF p_external_reference IS NOT NULL THEN
        SELECT order_id INTO new_order_id
        FROM orders
        WHERE external_reference = p_external_reference;
        IF FOUND THEN
            RETURN new_order_id;
        END IF;
    END IF;

    SELECT COUNT(*), COUNT(DISTINCT item.product_id)
    INTO item_count, distinct_product_count
    FROM jsonb_to_recordset(p_items) AS item(product_id BIGINT, quantity INTEGER);

    IF item_count <> distinct_product_count THEN
        RAISE EXCEPTION 'Duplicate product IDs in one order are not allowed'
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM jsonb_to_recordset(p_items) AS item(product_id BIGINT, quantity INTEGER)
        WHERE item.product_id IS NULL OR item.quantity IS NULL OR item.quantity <= 0
    ) THEN
        RAISE EXCEPTION 'Every order item must have a product_id and positive quantity'
            USING ERRCODE = '22023';
    END IF;

    PERFORM 1 FROM customers
    WHERE customer_id = p_customer_id AND status IN ('active', 'vip')
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Customer % is missing or cannot place orders', p_customer_id
            USING ERRCODE = '23503';
    END IF;

    SELECT concat_ws(', ', a.recipient_name, a.street, a.address_line2, a.city, a.postal_code, a.country_code)
    INTO order_address
    FROM customer_addresses AS a
    WHERE a.address_id = p_address_id
      AND a.customer_id = p_customer_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Address % does not belong to customer %', p_address_id, p_customer_id
            USING ERRCODE = '23503';
    END IF;

    -- Lock inventory in ascending product order to avoid order-vs-order deadlocks.
    FOR line IN
        SELECT item.product_id, item.quantity, i.available_quantity, p.is_active
        FROM jsonb_to_recordset(p_items) AS item(product_id BIGINT, quantity INTEGER)
        JOIN products AS p ON p.product_id = item.product_id
        JOIN inventory AS i ON i.product_id = item.product_id
        ORDER BY item.product_id
        FOR UPDATE OF i
    LOOP
        IF NOT line.is_active THEN
            RAISE EXCEPTION 'Product % is inactive', line.product_id
                USING ERRCODE = '23514';
        END IF;
        IF line.available_quantity < line.quantity THEN
            RAISE EXCEPTION 'Insufficient inventory for product % (available %, requested %)',
                line.product_id, line.available_quantity, line.quantity
                USING ERRCODE = '23514',
                      CONSTRAINT = 'inventory_sufficient_for_order_chk';
        END IF;
    END LOOP;

    IF (
        SELECT COUNT(*)
        FROM jsonb_to_recordset(p_items) AS item(product_id BIGINT, quantity INTEGER)
        JOIN products AS p ON p.product_id = item.product_id AND p.is_active
        JOIN inventory AS i ON i.product_id = item.product_id
    ) <> item_count THEN
        RAISE EXCEPTION 'One or more products are unavailable for sale'
            USING ERRCODE = '23503';
    END IF;

    INSERT INTO orders (
        external_reference, customer_id, address_id, order_date, shipping_address
    )
    VALUES (
        p_external_reference, p_customer_id, p_address_id, p_order_date, order_address
    )
    RETURNING order_id INTO new_order_id;

    FOR line IN
        SELECT item.product_id, item.quantity
        FROM jsonb_to_recordset(p_items) AS item(product_id BIGINT, quantity INTEGER)
        ORDER BY item.product_id
    LOOP
        INSERT INTO order_items (order_id, product_id, quantity, unit_price)
        SELECT new_order_id, p.product_id, line.quantity, p.price
        FROM products AS p
        WHERE p.product_id = line.product_id;
    END LOOP;

    RETURN new_order_id;
END;
$$;

CREATE OR REPLACE FUNCTION pay_order(
    p_order_id BIGINT,
    p_provider VARCHAR,
    p_provider_reference VARCHAR
)
RETURNS BIGINT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    order_row orders%ROWTYPE;
    new_payment_id BIGINT;
BEGIN
    SELECT * INTO order_row
    FROM orders
    WHERE order_id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Order % not found', p_order_id USING ERRCODE = 'P0002';
    END IF;

    IF order_row.status <> 'created' OR order_row.total_amount <= 0 THEN
        RAISE EXCEPTION 'Only a non-empty created order can be paid'
            USING ERRCODE = '23514';
    END IF;

    INSERT INTO payments (
        order_id, provider, provider_reference, amount, status
    )
    VALUES (
        p_order_id, p_provider, p_provider_reference, order_row.total_amount, 'captured'
    )
    RETURNING payment_id INTO new_payment_id;

    UPDATE orders SET status = 'paid' WHERE order_id = p_order_id;
    RETURN new_payment_id;
END;
$$;

CREATE OR REPLACE FUNCTION ship_order(
    p_order_id BIGINT,
    p_carrier VARCHAR,
    p_tracking_number VARCHAR
)
RETURNS BIGINT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    new_shipment_id BIGINT;
BEGIN
    PERFORM 1 FROM orders
    WHERE order_id = p_order_id AND status = 'paid'
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Only a paid order can be shipped'
            USING ERRCODE = '23514';
    END IF;

    INSERT INTO shipments (order_id, carrier, tracking_number)
    VALUES (p_order_id, p_carrier, p_tracking_number)
    RETURNING shipment_id INTO new_shipment_id;

    UPDATE orders SET status = 'shipped' WHERE order_id = p_order_id;
    RETURN new_shipment_id;
END;
$$;

CREATE OR REPLACE FUNCTION cancel_order(p_order_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    order_row orders%ROWTYPE;
    line RECORD;
BEGIN
    SELECT * INTO order_row
    FROM orders
    WHERE order_id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Order % not found', p_order_id USING ERRCODE = 'P0002';
    END IF;
    IF order_row.status = 'cancelled' THEN
        RETURN;
    END IF;
    IF order_row.status NOT IN ('created', 'paid') THEN
        RAISE EXCEPTION 'Order % cannot be cancelled from status %',
            p_order_id, order_row.status
            USING ERRCODE = '23514';
    END IF;

    UPDATE orders SET status = 'cancelled' WHERE order_id = p_order_id;
    UPDATE payments SET status = 'refunded' WHERE order_id = p_order_id;

    FOR line IN
        SELECT product_id, quantity
        FROM order_items
        WHERE order_id = p_order_id
        ORDER BY product_id
    LOOP
        UPDATE inventory
        SET available_quantity = available_quantity + line.quantity,
            updated_at = clock_timestamp()
        WHERE product_id = line.product_id;

        INSERT INTO inventory_movements (
            product_id, order_id, movement_type, quantity_delta,
            details
        )
        VALUES (
            line.product_id, p_order_id, 'order_cancelled', line.quantity,
            jsonb_build_object('reason', 'order cancellation')
        );
    END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION delete_product(p_product_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    DELETE FROM inventory WHERE product_id = p_product_id;
    DELETE FROM products WHERE product_id = p_product_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product % not found', p_product_id USING ERRCODE = 'P0002';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION mark_shipment_delivered(p_order_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    PERFORM 1 FROM orders
    WHERE order_id = p_order_id AND status = 'shipped'
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Only a shipped order can be delivered'
            USING ERRCODE = '23514';
    END IF;

    UPDATE shipments
    SET status = 'delivered', delivered_at = clock_timestamp()
    WHERE order_id = p_order_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Shipped order % has no shipment record', p_order_id
            USING ERRCODE = '23514';
    END IF;

    UPDATE orders SET status = 'delivered' WHERE order_id = p_order_id;
END;
$$;

CREATE OR REPLACE FUNCTION customer_lifetime_value(p_customer_id BIGINT)
RETURNS NUMERIC(14, 2)
LANGUAGE SQL
STABLE
AS $$
    SELECT COALESCE(SUM(total_amount), 0)::NUMERIC(14, 2)
    FROM orders
    WHERE customer_id = p_customer_id
      AND status IN ('paid', 'shipped', 'delivered')
$$;
