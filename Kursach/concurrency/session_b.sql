BEGIN;
SELECT place_order(
    (SELECT customer_id FROM customers WHERE email = 'customer.00002@example.test'),
    (SELECT address_id FROM customer_addresses
     WHERE customer_id = (SELECT customer_id FROM customers
                         WHERE email = 'customer.00002@example.test')
       AND is_default
     LIMIT 1),
    jsonb_build_array(jsonb_build_object(
        'product_id', (SELECT product_id FROM products WHERE sku = 'DEMO-SKU-0080'),
        'quantity', 1
    )),
    'race-session-b-' || gen_random_uuid()
);
COMMIT;
