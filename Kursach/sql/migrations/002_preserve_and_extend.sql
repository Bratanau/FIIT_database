-- Upgrade in place: add delivery and product logistics attributes without
-- dropping tables or rewriting existing customer/order/product identifiers.
BEGIN;

ALTER TABLE orders
    ADD COLUMN delivery_instructions VARCHAR(500);

UPDATE orders
SET delivery_instructions = 'Please contact the recipient before delivery.'
WHERE status IN ('paid', 'shipped')
  AND delivery_instructions IS NULL;

ALTER TABLE products
    ADD COLUMN weight_kg NUMERIC(9, 3) NOT NULL DEFAULT 0.100;

ALTER TABLE products
    ADD CONSTRAINT products_weight_positive_chk CHECK (weight_kg > 0);

ALTER TABLE orders
    ADD COLUMN promised_delivery_at TIMESTAMPTZ;

UPDATE orders
SET promised_delivery_at = order_date + INTERVAL '5 days'
WHERE status IN ('paid', 'shipped', 'delivered')
  AND promised_delivery_at IS NULL;

COMMIT;
