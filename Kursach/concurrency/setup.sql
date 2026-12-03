-- Run once as the database owner before opening two independent psql sessions.
BEGIN;
SELECT cancel_order(order_id)
FROM orders
WHERE external_reference LIKE 'race-session-%'
  AND status IN ('created', 'paid');
UPDATE inventory
SET available_quantity = 1
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-SKU-0080');
COMMIT;
