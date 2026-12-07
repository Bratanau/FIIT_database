import os
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from decimal import Decimal, ROUND_HALF_UP

import psycopg
import pytest
from fastapi.testclient import TestClient
from psycopg.conninfo import make_conninfo

from app.database import connection_string
from app.main import app


pytestmark = pytest.mark.skipif(
    os.getenv("RUN_INTEGRATION_TESTS", "1") != "1",
    reason="set RUN_INTEGRATION_TESTS=1 to run PostgreSQL integration tests",
)


def admin_conninfo() -> str:
    return make_conninfo(
        host=os.getenv("DB_HOST", "localhost"),
        port=os.getenv("DB_PORT", "5432"),
        dbname=os.getenv("DB_NAME", "online_store"),
        user=os.getenv("DB_OWNER", "online_store_owner"),
        password=os.getenv("DB_OWNER_PASSWORD", ""),
    )


def find_customer_and_address(email: str) -> tuple[int, int]:
    with psycopg.connect(connection_string()) as connection:
        row = connection.execute(
            """
            SELECT c.customer_id, a.address_id
            FROM customers c
            JOIN customer_addresses a USING (customer_id)
            WHERE c.email = %s AND a.is_default
            """,
            (email,),
        ).fetchone()
    assert row is not None
    return row[0], row[1]


def find_product(sku: str) -> tuple[int, int, float, float]:
    with psycopg.connect(connection_string()) as connection:
        row = connection.execute(
            """
            SELECT p.product_id, i.available_quantity, p.price, p.discount_percent
            FROM products p
            JOIN inventory i USING (product_id)
            WHERE p.sku = %s
            """,
            (sku,),
        ).fetchone()
    assert row is not None
    return row[0], row[1], float(row[2]), float(row[3])


@pytest.fixture()
def client():
    with TestClient(app) as test_client:
        yield test_client


def test_health_and_collection_filters(client: TestClient) -> None:
    assert client.get("/health").json() == {"status": "ok"}
    response = client.get("/products", params={"active": "true", "limit": 5, "sort_by": "price"})
    assert response.status_code == 200
    assert 1 <= len(response.json()) <= 5
    prices = [float(row["price"]) for row in response.json()]
    assert prices == sorted(prices)
    assert client.get("/orders", params={"status": "delivered", "limit": 3}).status_code == 200


def test_customer_crud_and_email_normalization(client: TestClient) -> None:
    suffix = uuid.uuid4().hex[:12]
    created = client.post(
        "/customers",
        json={
            "first_name": "Test",
            "last_name": "Customer",
            "email": f"  {suffix}@example.test  ",
            "phone": "+7-900-100-20-30",
        },
    )
    assert created.status_code == 201, created.text
    customer = created.json()
    assert customer["email"] == f"{suffix}@example.test"

    updated = client.patch(
        f"/customers/{customer['customer_id']}",
        json={"status": "vip"},
    )
    assert updated.status_code == 200
    assert updated.json()["status"] == "vip"

    address_payload = {
        "label": "Home",
        "recipient_name": "Test Customer",
        "city": "Москва",
        "street": "Тестовая, 1",
        "postal_code": "101000",
        "is_default": True,
    }
    first_address = client.post(
        f"/customers/{customer['customer_id']}/addresses",
        json=address_payload,
    )
    assert first_address.status_code == 201, first_address.text
    address_payload["label"] = "Office"
    second_address = client.post(
        f"/customers/{customer['customer_id']}/addresses",
        json=address_payload,
    )
    assert second_address.status_code == 201, second_address.text

    details = client.get(f"/customers/{customer['customer_id']}")
    assert details.status_code == 200
    assert [address["label"] for address in details.json()["addresses"] if address["is_default"]] == [
        "Office"
    ]
    assert client.delete(f"/customers/{customer['customer_id']}").status_code == 204
    assert client.get(f"/customers/{customer['customer_id']}").status_code == 404


def test_product_crud_and_inventory_setup(client: TestClient) -> None:
    category = next(
        row for row in client.get("/categories").json()
        if row["category_name"] == "Electronics"
    )
    sku = "TEST-CRUD-" + uuid.uuid4().hex[:12].upper()
    created = client.post(
        "/products",
        json={
            "sku": sku,
            "product_name": "API CRUD product",
            "category_id": category["category_id"],
            "price": "123.45",
            "initial_quantity": 7,
            "reorder_point": 2,
        },
    )
    assert created.status_code == 201, created.text
    product = created.json()
    assert product["available_quantity"] == 7
    assert client.get(f"/products/{product['product_id']}").status_code == 200
    updated = client.patch(
        f"/products/{product['product_id']}",
        json={"price": "222.22", "is_active": False},
    )
    assert updated.status_code == 200
    assert Decimal(str(updated.json()["price"])) == Decimal("222.22")
    assert client.delete(f"/products/{product['product_id']}").status_code == 204
    assert client.get(f"/products/{product['product_id']}").status_code == 404


def test_order_workflow_reserves_and_restores_inventory(client: TestClient) -> None:
    customer_id, address_id = find_customer_and_address("customer.00001@example.test")
    product_id, stock_before, price, discount = find_product("DEMO-SKU-0001")
    reference = "test-workflow-" + uuid.uuid4().hex
    order = client.post(
        "/orders",
        json={
            "customer_id": customer_id,
            "address_id": address_id,
            "external_reference": reference,
            "delivery_instructions": "Позвонить перед доставкой",
            "items": [{"product_id": product_id, "quantity": 2}],
        },
    )
    assert order.status_code == 201, order.text
    payload = order.json()
    assert payload["delivery_instructions"] == "Позвонить перед доставкой"
    duplicate = client.post(
        "/orders",
        json={
            "customer_id": customer_id,
            "address_id": address_id,
            "external_reference": reference,
            "items": [{"product_id": product_id, "quantity": 1}],
        },
    )
    assert duplicate.status_code == 409, duplicate.text
    expected_total = (Decimal(2) * Decimal(str(price)) * (1 - Decimal(str(discount)) / 100)).quantize(
        Decimal("0.01"), rounding=ROUND_HALF_UP
    )
    assert Decimal(str(payload["total_amount"])) == expected_total
    assert find_product("DEMO-SKU-0001")[1] == stock_before - 2

    paid = client.post(
        f"/orders/{payload['order_id']}/pay",
        json={"provider": "test-provider", "provider_reference": reference + "-pay"},
    )
    assert paid.status_code == 200, paid.text
    shipped = client.post(
        f"/orders/{payload['order_id']}/ship",
        json={"carrier": "Test Carrier", "tracking_number": reference + "-track"},
    )
    assert shipped.status_code == 200, shipped.text
    delivered = client.post(f"/orders/{payload['order_id']}/deliver")
    assert delivered.status_code == 200, delivered.text
    assert client.get(f"/orders/{payload['order_id']}").json()["status"] == "delivered"

    # Completed orders cannot be silently cancelled or have reserved stock returned.
    assert client.delete(f"/orders/{payload['order_id']}").status_code == 409


def test_fully_discounted_order_can_be_paid(client: TestClient) -> None:
    customer_id, address_id = find_customer_and_address("customer.00001@example.test")
    category_id = client.get("/categories").json()[0]["category_id"]
    reference = "test-free-" + uuid.uuid4().hex
    product = client.post(
        "/products",
        json={
            "sku": reference.upper(),
            "product_name": "Fully discounted test product",
            "category_id": category_id,
            "price": "100.00",
            "discount_percent": "100",
            "initial_quantity": 1,
        },
    )
    assert product.status_code == 201, product.text
    order = client.post(
        "/orders",
        json={
            "customer_id": customer_id,
            "address_id": address_id,
            "external_reference": reference,
            "items": [{"product_id": product.json()["product_id"], "quantity": 1}],
        },
    )
    assert order.status_code == 201, order.text
    assert Decimal(str(order.json()["total_amount"])) == 0
    order_id = order.json()["order_id"]
    paid = client.post(
        f"/orders/{order_id}/pay",
        json={"provider": "test-provider", "provider_reference": reference},
    )
    assert paid.status_code == 200, paid.text
    with psycopg.connect(connection_string()) as connection:
        assert connection.execute(
            "SELECT amount, status FROM payments WHERE order_id = %s", (order_id,)
        ).fetchone() == (Decimal(0), "captured")
    assert client.delete(f"/orders/{order_id}").status_code == 204


def test_failed_multi_item_order_rolls_back_all_reservations(client: TestClient) -> None:
    customer_id, address_id = find_customer_and_address("customer.00002@example.test")
    valid_id, valid_stock, _, _ = find_product("DEMO-SKU-0060")
    empty_id, empty_stock, _, _ = find_product("DEMO-SKU-0079")
    assert empty_stock == 0
    reference = "test-rollback-" + uuid.uuid4().hex

    response = client.post(
        "/orders",
        json={
            "customer_id": customer_id,
            "address_id": address_id,
            "external_reference": reference,
            "items": [
                {"product_id": valid_id, "quantity": 1},
                {"product_id": empty_id, "quantity": 1},
            ],
        },
    )
    assert response.status_code == 409
    assert find_product("DEMO-SKU-0060")[1] == valid_stock
    with psycopg.connect(connection_string()) as connection:
        assert connection.execute(
            "SELECT count(*) FROM orders WHERE external_reference = %s",
            (reference,),
        ).fetchone()[0] == 0


def test_concurrent_last_unit_is_reserved_exactly_once(client: TestClient) -> None:
    product_id, _, _, _ = find_product("DEMO-SKU-0080")
    with psycopg.connect(admin_conninfo()) as admin:
        admin.execute(
            "UPDATE inventory SET available_quantity = 1 WHERE product_id = %s",
            (product_id,),
        )

    first_customer = find_customer_and_address("customer.00001@example.test")
    second_customer = find_customer_and_address("customer.00002@example.test")
    first_reserved = threading.Event()
    second_started = threading.Event()
    reference_a = "test-race-a-" + uuid.uuid4().hex
    reference_b = "test-race-b-" + uuid.uuid4().hex

    def place(
        customer_address: tuple[int, int],
        reference: str,
        hold: bool,
        started: threading.Event | None = None,
    ) -> tuple[str, int | str, int]:
        customer_id, address_id = customer_address
        backend_pid = -1
        try:
            with psycopg.connect(connection_string()) as connection:
                backend_pid = connection.execute("SELECT pg_backend_pid()").fetchone()[0]
                if started:
                    started.set()
                order_id = connection.execute(
                    """
                    SELECT place_order(
                        %s, %s,
                        jsonb_build_array(jsonb_build_object('product_id', %s, 'quantity', 1)),
                        %s, clock_timestamp()
                    )
                    """,
                    (customer_id, address_id, product_id, reference),
                ).fetchone()[0]
                if hold:
                    first_reserved.set()
                    time.sleep(2.0)
                return "ok", order_id, backend_pid
        except psycopg.Error as error:
            if hold:
                first_reserved.set()
            return "error", error.sqlstate or "unknown", backend_pid

    with ThreadPoolExecutor(max_workers=2) as executor:
        first = executor.submit(place, first_customer, reference_a, True)
        assert first_reserved.wait(timeout=5)
        second = executor.submit(place, second_customer, reference_b, False, second_started)
        assert second_started.wait(timeout=5)
        first_result = first.result(timeout=10)
        second_result = second.result(timeout=10)
    results = [first_result, second_result]
    assert sum(result[0] == "ok" for result in results) == 1, results
    assert sum(result[0] == "error" for result in results) == 1, results
    assert any(result[0] == "error" and result[1] == "23514" for result in results), results
    assert first_result[2] != second_result[2], results

    winning_reference = reference_a if first_result[0] == "ok" else reference_b
    with psycopg.connect(connection_string()) as connection:
        connection.execute(
            "SELECT cancel_order(order_id) FROM orders WHERE external_reference = %s",
            (winning_reference,),
        )
    assert find_product("DEMO-SKU-0080")[1] == 1


def test_monthly_materialized_report_matches_control_data(client: TestClient) -> None:
    customer_id, address_id = find_customer_and_address("customer.00003@example.test")
    product_id, _, price, discount = find_product("DEMO-SKU-0002")
    quantity = 3
    expected_line = (
        Decimal(quantity)
        * Decimal(str(price))
        * (1 - Decimal(str(discount)) / 100)
    ).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    reference = "test-report-" + uuid.uuid4().hex
    created = client.post(
        "/orders",
        json={
            "customer_id": customer_id,
            "address_id": address_id,
            "external_reference": reference,
            "items": [{"product_id": product_id, "quantity": quantity}],
        },
    )
    assert created.status_code == 201, created.text
    order_id = created.json()["order_id"]
    assert client.post(
        f"/orders/{order_id}/pay",
        json={"provider": "test", "provider_reference": reference + "-payment"},
    ).status_code == 200
    assert client.post("/reports/monthly/refresh").status_code == 200

    order_date = created.json()["order_date"][:7]
    report_rows = client.get("/reports/monthly").json()
    month = next(row for row in report_rows if row["sales_month"][:7] == order_date)
    with psycopg.connect(connection_string()) as connection:
        expected_month_revenue = connection.execute(
            """
            SELECT SUM(oi.line_total)
            FROM orders o
            JOIN order_items oi USING (order_id)
            WHERE o.status IN ('paid', 'shipped', 'delivered')
              AND date_trunc('month', o.order_date) = date_trunc('month', %s::timestamptz)
            """,
            (created.json()["order_date"],),
        ).fetchone()[0]
    assert float(month["revenue"]) == float(expected_month_revenue)
    assert Decimal(str(month["revenue"])) >= expected_line


def test_seed_analytics_match_three_independent_control_queries(client: TestClient) -> None:
    with psycopg.connect(connection_string()) as connection:
        seed_order = connection.execute(
            """
            SELECT o.order_id, o.customer_id, o.total_amount,
                   COALESCE(SUM(oi.line_total), 0) AS detail_total,
                   COUNT(oi.product_id) AS detail_count
            FROM orders o
            LEFT JOIN order_items oi USING (order_id)
            WHERE o.external_reference = 'seed-order-00001'
            GROUP BY o.order_id
            """
        ).fetchone()
        assert seed_order is not None
        assert seed_order[2] == seed_order[3]
        assert seed_order[4] > 0

        customer_summary = connection.execute(
            """
            SELECT summary.lifetime_sales,
                   COALESCE(SUM(o.total_amount), 0)
            FROM v_customer_sales_summary summary
            LEFT JOIN orders o
              ON o.customer_id = summary.customer_id
             AND o.status IN ('paid', 'shipped', 'delivered')
            WHERE summary.customer_id = %s
            GROUP BY summary.customer_id, summary.lifetime_sales
            """,
            (seed_order[1],),
        ).fetchone()
        assert customer_summary is not None
        assert customer_summary[0] == customer_summary[1]

        view_counts = connection.execute(
            """
            SELECT
                (SELECT COUNT(*) FROM v_order_details WHERE order_id = %s),
                (SELECT COUNT(*) FROM order_items WHERE order_id = %s)
            """,
            (seed_order[0], seed_order[0]),
        ).fetchone()
        assert view_counts[0] == view_counts[1] == seed_order[4]
