-- Reproducible, idempotent sample dataset (1200 customers, 100 products,
-- 1600 orders and typically more than 3000 order lines).
BEGIN;

INSERT INTO categories (category_name, description) VALUES
    ('Electronics', 'Devices and electronic components'),
    ('Computers', 'Desktop and portable computers'),
    ('Smartphones', 'Mobile phones and accessories'),
    ('Audio', 'Headphones, speakers and audio equipment'),
    ('Home', 'Smart home and household equipment'),
    ('Office', 'Office and stationery supplies'),
    ('Gaming', 'Consoles and gaming accessories'),
    ('Photography', 'Cameras and photo accessories'),
    ('Networking', 'Routers and network equipment'),
    ('Wearables', 'Watches and wearable electronics')
ON CONFLICT (category_name) DO NOTHING;

UPDATE categories child
SET parent_category_id = parent.category_id
FROM categories parent
WHERE child.category_name IN (
        'Computers', 'Smartphones', 'Audio', 'Gaming',
        'Photography', 'Networking', 'Wearables'
    )
  AND parent.category_name = 'Electronics'
  AND child.parent_category_id IS NULL;

INSERT INTO customers (first_name, last_name, email, phone, status)
SELECT
    'Customer' || g,
    'Sample',
    'customer.' || lpad(g::TEXT, 5, '0') || '@example.test',
    '+7-900-' || lpad((g % 1000)::TEXT, 3, '0') || '-' || lpad((g % 10000)::TEXT, 4, '0'),
    CASE
        WHEN g % 19 = 0 THEN 'blocked'
        WHEN g % 7 = 0 THEN 'vip'
        ELSE 'active'
    END
FROM generate_series(1, 1200) AS series(g)
ON CONFLICT (email) DO NOTHING;

INSERT INTO customer_profiles (customer_id, birth_date, marketing_consent, preferences)
SELECT
    c.customer_id,
    DATE '1965-01-01' + (c.customer_id % 13000)::INTEGER,
    c.customer_id % 3 = 0,
    jsonb_build_object('preferred_language', 'ru', 'source', 'seed')
FROM customers c
WHERE c.email LIKE 'customer.%@example.test'
  AND c.customer_id % 2 = 0
ON CONFLICT (customer_id) DO NOTHING;

INSERT INTO customer_addresses (
    customer_id, label, recipient_name, city, street, postal_code, is_default
)
SELECT
    c.customer_id,
    'Home',
    c.first_name || ' ' || c.last_name,
    CASE c.customer_id % 5
        WHEN 0 THEN 'Москва'
        WHEN 1 THEN 'Санкт-Петербург'
        WHEN 2 THEN 'Казань'
        WHEN 3 THEN 'Екатеринбург'
        ELSE 'Новосибирск'
    END,
    'Улица ' || c.customer_id || ', дом ' || (1 + c.customer_id % 90),
    lpad((100000 + c.customer_id)::TEXT, 6, '0'),
    TRUE
FROM customers c
WHERE c.email LIKE 'customer.%@example.test'
ON CONFLICT DO NOTHING;

INSERT INTO customer_addresses (
    customer_id, label, recipient_name, city, street, postal_code, is_default
)
SELECT
    c.customer_id,
    'Office',
    c.first_name || ' ' || c.last_name,
    'Москва',
    'Бизнес-парк ' || (1 + c.customer_id % 30),
    lpad((120000 + c.customer_id)::TEXT, 6, '0'),
    FALSE
FROM customers c
WHERE c.email LIKE 'customer.%@example.test'
  AND c.customer_id % 10 = 0
  AND NOT EXISTS (
      SELECT 1
      FROM customer_addresses a
      WHERE a.customer_id = c.customer_id AND a.label = 'Office'
  );

INSERT INTO products (
    sku, product_name, category_id, price, discount_percent, is_active, weight_kg
)
SELECT
    'DEMO-SKU-' || lpad(g::TEXT, 4, '0'),
    'Sample product ' || lpad(g::TEXT, 3, '0'),
    category.category_id,
    (99.00 + ((g * 7919) % 120000))::NUMERIC(12, 2),
    CASE WHEN g % 11 = 0 THEN 10.00 ELSE 0.00 END,
    CASE WHEN g > 80 AND g % 17 = 0 THEN FALSE ELSE TRUE END,
    (0.1 + (g % 500) / 1000.0)::NUMERIC(9, 3)
FROM generate_series(1, 100) AS series(g)
CROSS JOIN LATERAL (
    SELECT category_id
    FROM categories
    WHERE category_name = CASE
        WHEN g % 10 = 0 THEN 'Computers'
        WHEN g % 10 = 1 THEN 'Smartphones'
        WHEN g % 10 = 2 THEN 'Audio'
        WHEN g % 10 = 3 THEN 'Home'
        WHEN g % 10 = 4 THEN 'Office'
        WHEN g % 10 = 5 THEN 'Gaming'
        WHEN g % 10 = 6 THEN 'Photography'
        WHEN g % 10 = 7 THEN 'Networking'
        WHEN g % 10 = 8 THEN 'Wearables'
        ELSE 'Electronics'
    END
) AS category
ON CONFLICT (sku) DO NOTHING;

INSERT INTO inventory (product_id, available_quantity, reorder_point)
SELECT
    p.product_id,
    CASE
        WHEN p.sku = 'DEMO-SKU-0080' THEN 1
        WHEN right(p.sku, 4)::INTEGER BETWEEN 1 AND 60 THEN 100000
        WHEN right(p.sku, 4)::INTEGER = 79 THEN 0
        ELSE 1000
    END,
    10
FROM products p
WHERE p.sku LIKE 'DEMO-SKU-%'
ON CONFLICT (product_id) DO NOTHING;

DO $$
DECLARE
    eligible_customers BIGINT[];
    product_ids BIGINT[];
    customer_id_value BIGINT;
    address_id_value BIGINT;
    order_id_value BIGINT;
    items_value JSONB;
    g INTEGER;
    line_count INTEGER;
    line_number INTEGER;
    product_number INTEGER;
    external_reference_value VARCHAR(100);
BEGIN
    SELECT array_agg(customer_id ORDER BY customer_id)
    INTO eligible_customers
    FROM customers
    WHERE email LIKE 'customer.%@example.test'
      AND status IN ('active', 'vip');

    SELECT array_agg(product_id ORDER BY right(sku, 4)::INTEGER)
    INTO product_ids
    FROM products
    WHERE sku LIKE 'DEMO-SKU-%'
      AND right(sku, 4)::INTEGER BETWEEN 1 AND 60;

    FOR g IN 1..1600 LOOP
        external_reference_value := 'seed-order-' || lpad(g::TEXT, 5, '0');
        IF EXISTS (
            SELECT 1 FROM orders WHERE external_reference = external_reference_value
        ) THEN
            CONTINUE;
        END IF;

        customer_id_value :=
            eligible_customers[1 + ((g - 1) % array_length(eligible_customers, 1))];

        SELECT address_id INTO address_id_value
        FROM customer_addresses
        WHERE customer_id = customer_id_value AND is_default
        ORDER BY address_id
        LIMIT 1;

        line_count := 1 + (g % 3);
        items_value := '[]'::JSONB;
        FOR line_number IN 1..line_count LOOP
            product_number := 1 + ((g * 13 + line_number * 7) % 60);
            items_value := items_value || jsonb_build_array(
                jsonb_build_object(
                    'product_id', product_ids[product_number],
                    'quantity', 1 + ((g + line_number) % 4)
                )
            );
        END LOOP;

        order_id_value := place_order(
            customer_id_value,
            address_id_value,
            items_value,
            external_reference_value,
            TIMESTAMPTZ '2024-01-01 09:00:00+00'
                + ((g - 1) % 900) * INTERVAL '1 day'
                + (g % 12) * INTERVAL '1 hour'
        );

        IF g % 13 = 0 THEN
            PERFORM cancel_order(order_id_value);
        ELSIF g % 3 <> 0 THEN
            PERFORM pay_order(
                order_id_value, 'seed-provider',
                'seed-payment-' || lpad(g::TEXT, 5, '0')
            );

            IF g % 5 = 0 THEN
                PERFORM ship_order(
                    order_id_value,
                    'Seed Express',
                    'SEED-TRACK-' || lpad(g::TEXT, 5, '0')
                );
            END IF;

            IF g % 10 = 0 THEN
                PERFORM mark_shipment_delivered(order_id_value);
            END IF;
        END IF;
    END LOOP;
END;
$$;

COMMIT;

ANALYZE;
