CREATE INDEX orders_customer_date_idx
    ON orders (customer_id, order_date DESC, order_id DESC);

CREATE INDEX orders_status_date_idx
    ON orders (status, order_date DESC, order_id DESC);

CREATE INDEX orders_paid_date_idx
    ON orders (order_date DESC, order_id)
    WHERE status IN ('paid', 'shipped', 'delivered');

CREATE INDEX order_items_product_order_idx
    ON order_items (product_id, order_id)
    INCLUDE (quantity, unit_price, line_total);

CREATE INDEX products_category_active_price_idx
    ON products (category_id, price DESC)
    WHERE is_active;

CREATE INDEX addresses_customer_idx ON customer_addresses (customer_id, address_id);
CREATE INDEX inventory_movements_product_time_idx
    ON inventory_movements (product_id, occurred_at DESC);
CREATE INDEX audit_log_table_time_idx
    ON audit_log (table_name, changed_at DESC);
CREATE INDEX shipments_status_time_idx ON shipments (status, shipped_at DESC);
CREATE INDEX payments_status_time_idx ON payments (status, paid_at DESC);

ANALYZE;
