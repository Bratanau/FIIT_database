BEGIN;

ALTER TABLE payments DROP CONSTRAINT payments_amount_check;
ALTER TABLE payments ADD CONSTRAINT payments_amount_check CHECK (amount >= 0);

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

    IF order_row.status <> 'created' OR NOT EXISTS (
        SELECT 1 FROM order_items WHERE order_id = p_order_id
    ) THEN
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

COMMIT;
