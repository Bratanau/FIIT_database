from contextlib import asynccontextmanager
from typing import Any

import psycopg
from fastapi import Depends, FastAPI, HTTPException, Query, Request, Response, status
from psycopg.types.json import Jsonb
from psycopg_pool import ConnectionPool

from app.database import create_pool, transaction
from app.models import (
    AddressCreate,
    CategoryCreate,
    CategoryUpdate,
    CustomerCreate,
    CustomerUpdate,
    OrderCreate,
    OrderFilters,
    PaymentCreate,
    ProductCreate,
    ProductUpdate,
    ShipmentCreate,
)


@asynccontextmanager
async def lifespan(app: FastAPI):
    pool = create_pool()
    pool.open()
    app.state.pool = pool
    yield
    pool.close()


app = FastAPI(
    title="Online Store API",
    description=(
        "PostgreSQL-backed online-store system: catalog and customer CRUD, "
        "atomic stock reservation, payment/shipment workflows and sales analytics."
    ),
    version="1.0.0",
    lifespan=lifespan,
)


def get_pool(request: Request) -> ConnectionPool:
    return request.app.state.pool


def fetch_one(pool: ConnectionPool, query: str, params: tuple[Any, ...] = ()) -> dict[str, Any] | None:
    with pool.connection() as connection:
        with connection.transaction():
            return connection.execute(query, params).fetchone()


def fetch_all(pool: ConnectionPool, query: str, params: tuple[Any, ...] = ()) -> list[dict[str, Any]]:
    with pool.connection() as connection:
        with connection.transaction():
            return list(connection.execute(query, params).fetchall())


def update_fields(
    pool: ConnectionPool,
    table: str,
    identifier_column: str,
    identifier: int,
    values: dict[str, Any],
    allowed_fields: set[str],
) -> dict[str, Any]:
    fields = {key: value for key, value in values.items() if key in allowed_fields}
    if not fields:
        raise HTTPException(status_code=400, detail="No fields to update")
    assignments = ", ".join(f"{key} = %s" for key in fields)
    params = (*fields.values(), identifier)
    query = (
        f"UPDATE {table} SET {assignments} "
        f"WHERE {identifier_column} = %s RETURNING *"
    )
    row = fetch_one(pool, query, params)
    if row is None:
        raise HTTPException(status_code=404, detail=f"{table.rstrip('s').title()} not found")
    return row


@app.exception_handler(psycopg.Error)
async def postgres_error_handler(_: Request, error: psycopg.Error) -> Response:
    code = error.sqlstate or "XXXXX"
    message = error.diag.message_primary if error.diag else "Database operation failed"
    if code == "23505":
        http_status = 409
    elif code == "23503":
        http_status = 409
    elif code in {"23514", "40001", "40P01", "55P03"}:
        http_status = 409
    elif code in {"22023", "22P02", "22003"}:
        http_status = 422
    elif code == "P0002":
        http_status = 404
    else:
        http_status = 500
        message = "Unexpected database error"
    from fastapi.responses import JSONResponse

    return JSONResponse(
        status_code=http_status,
        content={"detail": message, "sqlstate": code},
    )


@app.get("/health", tags=["system"])
def health(request: Request) -> dict[str, str]:
    fetch_one(get_pool(request), "SELECT 1 AS ok")
    return {"status": "ok"}


@app.get("/categories", tags=["catalog"])
def list_categories(
    request: Request,
    parent_category_id: int | None = Query(default=None, gt=0),
    limit: int = Query(default=100, ge=1, le=200),
    offset: int = Query(default=0, ge=0),
) -> list[dict[str, Any]]:
    return fetch_all(
        get_pool(request),
        """
        SELECT category_id, category_name, parent_category_id, description, created_at
        FROM categories
        WHERE (%s::BIGINT IS NULL OR parent_category_id = %s)
        ORDER BY category_name, category_id
        LIMIT %s OFFSET %s
        """,
        (parent_category_id, parent_category_id, limit, offset),
    )


@app.post("/categories", status_code=status.HTTP_201_CREATED, tags=["catalog"])
def create_category(payload: CategoryCreate, request: Request) -> dict[str, Any]:
    return fetch_one(
        get_pool(request),
        """
        INSERT INTO categories (category_name, parent_category_id, description)
        VALUES (%s, %s, %s)
        RETURNING *
        """,
        (payload.category_name.strip(), payload.parent_category_id, payload.description),
    )


@app.patch("/categories/{category_id}", tags=["catalog"])
def update_category(
    category_id: int,
    payload: CategoryUpdate,
    request: Request,
) -> dict[str, Any]:
    return update_fields(
        get_pool(request), "categories", "category_id", category_id,
        payload.model_dump(exclude_unset=True),
        {"category_name", "parent_category_id", "description"},
    )


@app.delete("/categories/{category_id}", status_code=status.HTTP_204_NO_CONTENT, tags=["catalog"])
def delete_category(category_id: int, request: Request) -> Response:
    row = fetch_one(
        get_pool(request),
        "DELETE FROM categories WHERE category_id = %s RETURNING category_id",
        (category_id,),
    )
    if row is None:
        raise HTTPException(status_code=404, detail="Category not found")
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@app.get("/customers", tags=["customers"])
def list_customers(
    request: Request,
    q: str | None = Query(default=None, max_length=100),
    customer_status: str | None = Query(default=None, alias="status"),
    sort_by: str = Query(default="customer_id", pattern="^(customer_id|first_name|last_name|registered_at|status)$"),
    sort_order: str = Query(default="asc", pattern="^(asc|desc)$"),
    limit: int = Query(default=50, ge=1, le=200),
    offset: int = Query(default=0, ge=0),
) -> list[dict[str, Any]]:
    rows = fetch_all(
        get_pool(request),
        f"""
        SELECT customer_id, first_name, last_name, email, phone, status, registered_at
        FROM customers
        WHERE (%s::TEXT IS NULL OR status = %s)
          AND (%s::TEXT IS NULL OR
               first_name ILIKE '%%' || %s || '%%' OR
               last_name ILIKE '%%' || %s || '%%' OR
               email ILIKE '%%' || %s || '%%')
        ORDER BY {sort_by} {sort_order.upper()}, customer_id
        LIMIT %s OFFSET %s
        """,
        (customer_status, customer_status, q, q, q, q, limit, offset),
    )
    return rows


@app.post("/customers", status_code=status.HTTP_201_CREATED, tags=["customers"])
def create_customer(payload: CustomerCreate, request: Request) -> dict[str, Any]:
    pool = get_pool(request)
    with transaction(pool) as connection:
        customer = connection.execute(
            """
            INSERT INTO customers (first_name, last_name, email, phone, status)
            VALUES (%s, %s, %s, %s, %s)
            RETURNING customer_id, first_name, last_name, email, phone, status, registered_at
            """,
            (
                payload.first_name,
                payload.last_name,
                payload.email,
                payload.phone,
                payload.status,
            ),
        ).fetchone()
        connection.execute(
            """
            INSERT INTO customer_profiles (customer_id, birth_date, marketing_consent)
            VALUES (%s, %s, %s)
            """,
            (customer["customer_id"], payload.birth_date, payload.marketing_consent),
        )
    return customer


@app.get("/customers/{customer_id}", tags=["customers"])
def get_customer(customer_id: int, request: Request) -> dict[str, Any]:
    customer = fetch_one(
        get_pool(request),
        """
        SELECT c.customer_id, c.first_name, c.last_name, c.email, c.phone, c.status,
               c.registered_at, p.birth_date, p.marketing_consent,
               customer_lifetime_value(c.customer_id) AS lifetime_sales
        FROM customers AS c
        LEFT JOIN customer_profiles AS p USING (customer_id)
        WHERE c.customer_id = %s
        """,
        (customer_id,),
    )
    if customer is None:
        raise HTTPException(status_code=404, detail="Customer not found")
    customer["addresses"] = fetch_all(
        get_pool(request),
        """
        SELECT address_id, label, recipient_name, country_code, city, street,
               postal_code, address_line2, is_default
        FROM customer_addresses
        WHERE customer_id = %s
        ORDER BY is_default DESC, address_id
        """,
        (customer_id,),
    )
    return customer


@app.patch("/customers/{customer_id}", tags=["customers"])
def update_customer(
    customer_id: int,
    payload: CustomerUpdate,
    request: Request,
) -> dict[str, Any]:
    values = payload.model_dump(exclude_unset=True, exclude_none=True)
    if "email" in values:
        values["email"] = values["email"].strip().lower()
    for field in ("first_name", "last_name", "phone"):
        if field in values:
            values[field] = values[field].strip()
    return update_fields(
        get_pool(request), "customers", "customer_id", customer_id, values,
        {"first_name", "last_name", "email", "phone", "status"},
    )


@app.delete("/customers/{customer_id}", status_code=status.HTTP_204_NO_CONTENT, tags=["customers"])
def delete_customer(customer_id: int, request: Request) -> Response:
    row = fetch_one(
        get_pool(request),
        "DELETE FROM customers WHERE customer_id = %s RETURNING customer_id",
        (customer_id,),
    )
    if row is None:
        raise HTTPException(status_code=404, detail="Customer not found")
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@app.post(
    "/customers/{customer_id}/addresses",
    status_code=status.HTTP_201_CREATED,
    tags=["customers"],
)
def create_address(
    customer_id: int,
    payload: AddressCreate,
    request: Request,
) -> dict[str, Any]:
    with transaction(get_pool(request)) as connection:
        customer = connection.execute(
            "SELECT customer_id FROM customers WHERE customer_id = %s FOR UPDATE",
            (customer_id,),
        ).fetchone()
        if customer is None:
            raise HTTPException(status_code=404, detail="Customer not found")
        if payload.is_default:
            connection.execute(
                """
                UPDATE customer_addresses
                SET is_default = FALSE
                WHERE customer_id = %s AND is_default
                """,
                (customer_id,),
            )
        row = connection.execute(
            """
            INSERT INTO customer_addresses (
                customer_id, label, recipient_name, country_code, city, street,
                postal_code, address_line2, is_default
            )
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)
            RETURNING *
            """,
            (
                customer_id,
                payload.label.strip(),
                payload.recipient_name.strip(),
                payload.country_code,
                payload.city.strip(),
                payload.street.strip(),
                payload.postal_code.strip(),
                payload.address_line2,
                payload.is_default,
            ),
        ).fetchone()
    return row


@app.delete("/addresses/{address_id}", status_code=status.HTTP_204_NO_CONTENT, tags=["customers"])
def delete_address(address_id: int, request: Request) -> Response:
    row = fetch_one(
        get_pool(request),
        "DELETE FROM customer_addresses WHERE address_id = %s RETURNING address_id",
        (address_id,),
    )
    if row is None:
        raise HTTPException(status_code=404, detail="Address not found")
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@app.get("/products", tags=["catalog"])
def list_products(
    request: Request,
    q: str | None = Query(default=None, max_length=100),
    category_id: int | None = Query(default=None, gt=0),
    active: bool | None = None,
    min_price: float | None = Query(default=None, ge=0),
    max_price: float | None = Query(default=None, ge=0),
    sort_by: str = Query(default="product_name", pattern="^(product_name|price|created_at|sku)$"),
    sort_order: str = Query(default="asc", pattern="^(asc|desc)$"),
    limit: int = Query(default=50, ge=1, le=200),
    offset: int = Query(default=0, ge=0),
) -> list[dict[str, Any]]:
    if min_price is not None and max_price is not None and min_price > max_price:
        raise HTTPException(status_code=422, detail="min_price cannot exceed max_price")
    return fetch_all(
        get_pool(request),
        f"""
        SELECT p.product_id, p.sku, p.product_name, p.category_id,
               c.category_name, p.price, p.discount_percent, p.is_active,
               p.weight_kg, i.available_quantity, i.reorder_point
        FROM products AS p
        JOIN categories AS c USING (category_id)
        JOIN inventory AS i USING (product_id)
        WHERE (%s::TEXT IS NULL OR p.product_name ILIKE '%%' || %s || '%%'
               OR p.sku ILIKE '%%' || %s || '%%')
          AND (%s::BIGINT IS NULL OR p.category_id = %s)
          AND (%s::BOOLEAN IS NULL OR p.is_active = %s)
          AND (%s::NUMERIC IS NULL OR p.price >= %s)
          AND (%s::NUMERIC IS NULL OR p.price <= %s)
        ORDER BY p.{sort_by} {sort_order.upper()}, p.product_id
        LIMIT %s OFFSET %s
        """,
        (
            q, q, q,
            category_id, category_id,
            active, active,
            min_price, min_price,
            max_price, max_price,
            limit, offset,
        ),
    )


@app.post("/products", status_code=status.HTTP_201_CREATED, tags=["catalog"])
def create_product(payload: ProductCreate, request: Request) -> dict[str, Any]:
    pool = get_pool(request)
    with transaction(pool) as connection:
        product = connection.execute(
            """
            INSERT INTO products (
                sku, product_name, category_id, price, discount_percent,
                is_active, weight_kg
            )
            VALUES (%s, %s, %s, %s, %s, %s, %s)
            RETURNING *
            """,
            (
                payload.sku,
                payload.product_name.strip(),
                payload.category_id,
                payload.price,
                payload.discount_percent,
                payload.is_active,
                payload.weight_kg,
            ),
        ).fetchone()
        connection.execute(
            """
            INSERT INTO inventory (product_id, available_quantity, reorder_point)
            VALUES (%s, %s, %s)
            """,
            (product["product_id"], payload.initial_quantity, payload.reorder_point),
        )
    product["available_quantity"] = payload.initial_quantity
    product["reorder_point"] = payload.reorder_point
    return product


@app.get("/products/{product_id}", tags=["catalog"])
def get_product(product_id: int, request: Request) -> dict[str, Any]:
    product = fetch_one(
        get_pool(request),
        """
        SELECT p.*, c.category_name, i.available_quantity, i.reorder_point
        FROM products p
        JOIN categories c USING (category_id)
        JOIN inventory i USING (product_id)
        WHERE p.product_id = %s
        """,
        (product_id,),
    )
    if product is None:
        raise HTTPException(status_code=404, detail="Product not found")
    return product


@app.patch("/products/{product_id}", tags=["catalog"])
def update_product(
    product_id: int,
    payload: ProductUpdate,
    request: Request,
) -> dict[str, Any]:
    return update_fields(
        get_pool(request), "products", "product_id", product_id,
        payload.model_dump(exclude_unset=True, exclude_none=True),
        {"product_name", "category_id", "price", "discount_percent", "is_active", "weight_kg"},
    )


@app.delete("/products/{product_id}", status_code=status.HTTP_204_NO_CONTENT, tags=["catalog"])
def delete_product(product_id: int, request: Request) -> Response:
    with transaction(get_pool(request)) as connection:
        connection.execute("SELECT delete_product(%s)", (product_id,))
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@app.get("/orders", tags=["orders"])
def list_orders(request: Request, filters: OrderFilters = Depends()) -> list[dict[str, Any]]:
    return fetch_all(
        get_pool(request),
        f"""
        SELECT o.order_id, o.external_reference, o.customer_id,
               c.first_name || ' ' || c.last_name AS customer_name,
               o.order_date, o.status, o.total_amount
        FROM orders AS o
        JOIN customers AS c USING (customer_id)
        WHERE (%s::TEXT IS NULL OR o.status = %s)
          AND (%s::BIGINT IS NULL OR o.customer_id = %s)
          AND (%s::TIMESTAMPTZ IS NULL OR o.order_date >= %s)
          AND (%s::TIMESTAMPTZ IS NULL OR o.order_date <= %s)
        ORDER BY o.{filters.sort_by} {filters.sort_order.upper()}, o.order_id
        LIMIT %s OFFSET %s
        """,
        (
            filters.status, filters.status,
            filters.customer_id, filters.customer_id,
            filters.from_date, filters.from_date,
            filters.to_date, filters.to_date,
            filters.limit, filters.offset,
        ),
    )


@app.post("/orders", status_code=status.HTTP_201_CREATED, tags=["orders"])
def create_order(payload: OrderCreate, request: Request) -> dict[str, Any]:
    pool = get_pool(request)
    items_json = [
        {"product_id": item.product_id, "quantity": item.quantity}
        for item in payload.items
    ]
    with transaction(pool) as connection:
        order = connection.execute(
            """
            SELECT place_order(%s, %s, %s::JSONB, %s, clock_timestamp()) AS order_id
            """,
            (
                payload.customer_id,
                payload.address_id,
                Jsonb(items_json),
                payload.external_reference,
            ),
        ).fetchone()
        if payload.delivery_instructions is not None:
            connection.execute(
                "UPDATE orders SET delivery_instructions = %s WHERE order_id = %s",
                (payload.delivery_instructions, order["order_id"]),
            )
    return get_order(order["order_id"], request)


def get_order(order_id: int, request: Request) -> dict[str, Any]:
    order = fetch_one(
        get_pool(request),
        """
        SELECT o.*, c.first_name, c.last_name, c.email,
               p.payment_id, p.provider, p.provider_reference, p.status AS payment_status,
               s.carrier, s.tracking_number, s.status AS shipment_status
        FROM orders o
        JOIN customers c USING (customer_id)
        LEFT JOIN payments p USING (order_id)
        LEFT JOIN shipments s USING (order_id)
        WHERE o.order_id = %s
        """,
        (order_id,),
    )
    if order is None:
        raise HTTPException(status_code=404, detail="Order not found")
    order["items"] = fetch_all(
        get_pool(request),
        """
        SELECT oi.product_id, p.sku, p.product_name, oi.quantity,
               oi.unit_price, oi.discount_percent, oi.line_total
        FROM order_items oi
        JOIN products p USING (product_id)
        WHERE oi.order_id = %s
        ORDER BY p.product_name
        """,
        (order_id,),
    )
    return order


@app.get("/orders/{order_id}", tags=["orders"])
def read_order(order_id: int, request: Request) -> dict[str, Any]:
    return get_order(order_id, request)


@app.post("/orders/{order_id}/pay", tags=["orders"])
def pay_order(order_id: int, payload: PaymentCreate, request: Request) -> dict[str, Any]:
    with transaction(get_pool(request)) as connection:
        payment = connection.execute(
            "SELECT pay_order(%s, %s, %s) AS payment_id",
            (order_id, payload.provider, payload.provider_reference),
        ).fetchone()
    return {"order_id": order_id, "payment_id": payment["payment_id"], "status": "paid"}


@app.post("/orders/{order_id}/ship", tags=["orders"])
def ship_order(order_id: int, payload: ShipmentCreate, request: Request) -> dict[str, Any]:
    with transaction(get_pool(request)) as connection:
        shipment = connection.execute(
            "SELECT ship_order(%s, %s, %s) AS shipment_id",
            (order_id, payload.carrier, payload.tracking_number),
        ).fetchone()
    return {"order_id": order_id, "shipment_id": shipment["shipment_id"], "status": "shipped"}


@app.post("/orders/{order_id}/deliver", tags=["orders"])
def deliver_order(order_id: int, request: Request) -> dict[str, Any]:
    with transaction(get_pool(request)) as connection:
        connection.execute("SELECT mark_shipment_delivered(%s)", (order_id,))
    return {"order_id": order_id, "status": "delivered"}


@app.delete("/orders/{order_id}", status_code=status.HTTP_204_NO_CONTENT, tags=["orders"])
def cancel_order(order_id: int, request: Request) -> Response:
    with transaction(get_pool(request)) as connection:
        connection.execute("SELECT cancel_order(%s)", (order_id,))
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@app.get("/reports/monthly", tags=["reports"])
def monthly_sales(request: Request) -> list[dict[str, Any]]:
    return fetch_all(
        get_pool(request),
        "SELECT * FROM mv_monthly_sales ORDER BY sales_month",
    )


@app.post("/reports/monthly/refresh", tags=["reports"])
def refresh_monthly_sales(request: Request) -> dict[str, str]:
    with transaction(get_pool(request)) as connection:
        connection.execute("CALL refresh_monthly_sales()")
    return {"status": "refreshed"}


@app.get("/reports/top-products", tags=["reports"])
def top_products(
    request: Request,
    limit: int = Query(default=10, ge=1, le=100),
) -> list[dict[str, Any]]:
    return fetch_all(
        get_pool(request),
        """
        WITH product_revenue AS (
            SELECT p.product_id, p.sku, p.product_name,
                   c.category_name,
                   SUM(oi.line_total)::NUMERIC(16, 2) AS revenue,
                   SUM(oi.quantity) AS units_sold,
                   COUNT(DISTINCT o.order_id) AS order_count
            FROM products p
            JOIN categories c USING (category_id)
            JOIN order_items oi USING (product_id)
            JOIN orders o USING (order_id)
            WHERE o.status IN ('paid', 'shipped', 'delivered')
            GROUP BY p.product_id, p.sku, p.product_name, c.category_name
        )
        SELECT *, RANK() OVER (ORDER BY revenue DESC) AS revenue_rank
        FROM product_revenue
        ORDER BY revenue DESC, product_id
        LIMIT %s
        """,
        (limit,),
    )
