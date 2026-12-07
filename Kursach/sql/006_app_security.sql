-- Executed by psql during first database initialization.
\getenv app_password APP_DB_PASSWORD
SELECT format('CREATE ROLE online_store_app LOGIN PASSWORD %L', :'app_password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'online_store_app')
\gexec

\getenv db_name POSTGRES_DB
SELECT format('GRANT CONNECT ON DATABASE %I TO online_store_app', :'db_name')
\gexec
GRANT USAGE ON SCHEMA public, benchmark TO online_store_app;

GRANT SELECT, INSERT, UPDATE, DELETE
    ON categories, customers, customer_profiles, customer_addresses, products
    TO online_store_app;
GRANT INSERT ON inventory TO online_store_app;
GRANT UPDATE (delivery_instructions) ON orders TO online_store_app;
GRANT SELECT
    ON inventory, orders, order_items, payments, shipments,
       v_order_details, v_customer_sales_summary, mv_monthly_sales,
       benchmark.order_facts
    TO online_store_app;

GRANT USAGE, SELECT ON SEQUENCE
    categories_category_id_seq,
    customers_customer_id_seq,
    customer_addresses_address_id_seq,
    products_product_id_seq
    TO online_store_app;

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON ALL PROCEDURES IN SCHEMA public FROM PUBLIC;

GRANT EXECUTE ON FUNCTION place_order(BIGINT, BIGINT, JSONB, VARCHAR, TIMESTAMPTZ) TO online_store_app;
GRANT EXECUTE ON FUNCTION pay_order(BIGINT, VARCHAR, VARCHAR) TO online_store_app;
GRANT EXECUTE ON FUNCTION ship_order(BIGINT, VARCHAR, VARCHAR) TO online_store_app;
GRANT EXECUTE ON FUNCTION cancel_order(BIGINT) TO online_store_app;
GRANT EXECUTE ON FUNCTION delete_product(BIGINT) TO online_store_app;
GRANT EXECUTE ON FUNCTION mark_shipment_delivered(BIGINT) TO online_store_app;
GRANT EXECUTE ON FUNCTION customer_lifetime_value(BIGINT) TO online_store_app;
GRANT EXECUTE ON PROCEDURE refresh_monthly_sales() TO online_store_app;
