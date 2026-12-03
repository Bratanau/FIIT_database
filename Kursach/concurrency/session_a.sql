-- Start session A first. It reserves the only unit and holds the row lock for
-- five seconds so session B can observe the contention.
BEGIN;
SELECT place_order(
    (SELECT customer_id FROM customers WHERE email = 'customer.00001@example.test'),
    (SELECT address_id FROM customer_addresses
     WHERE customer_id = (SELECT customer_id FROM customers
                         WHERE email = 'customer.00001@example.test')
       AND is_default
     LIMIT 1),
    jsonb_build_array(jsonb_build_object(
        'product_id', (SELECT product_id FROM products WHERE sku = 'DEMO-SKU-0080'),
        'quantity', 1
    )),
    'race-session-a-' || gen_random_uuid()
);
SELECT pg_sleep(5);
COMMIT;
