CREATE INDEX benchmark_facts_date_idx
    ON benchmark.order_facts (order_date);

CREATE INDEX benchmark_facts_customer_date_idx
    ON benchmark.order_facts (customer_id, order_date DESC);
