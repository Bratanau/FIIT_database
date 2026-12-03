CREATE INDEX benchmark_facts_date_customer_idx
    ON benchmark.order_facts (order_date, customer_id)
    INCLUDE (gross_amount, status);

CREATE INDEX benchmark_facts_customer_date_idx
    ON benchmark.order_facts (customer_id, order_date DESC)
    INCLUDE (gross_amount, status);

CREATE INDEX benchmark_facts_category_status_idx
    ON benchmark.order_facts (category_id, status)
    INCLUDE (gross_amount, item_count, order_date);
