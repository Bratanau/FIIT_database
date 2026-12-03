import pytest

from scripts.batch_load import validate_row


def test_batch_row_accepts_valid_json_and_normalizes_email() -> None:
    row = {
        "external_reference": "import-1",
        "customer_email": " Customer@example.test ",
        "address_label": "Home",
        "items_json": '[{"product_id": 12, "quantity": 2}]',
    }
    reference, email, _, items = validate_row(row)
    assert reference == "import-1"
    assert email == "customer@example.test"
    assert items == [{"product_id": 12, "quantity": 2}]


@pytest.mark.parametrize(
    "overrides",
    [
        {"external_reference": ""},
        {"customer_email": "bad"},
        {"address_label": ""},
        {"items_json": "not json"},
        {"items_json": "[]"},
        {"items_json": '[{"product_id": 1, "quantity": 1}, {"product_id": 1, "quantity": 2}]'},
        {"items_json": '[{"product_id": 1, "quantity": 0}]'},
    ],
)
def test_batch_row_rejects_invalid_input(overrides: dict[str, str]) -> None:
    row = {
        "external_reference": "import-1",
        "customer_email": "customer@example.test",
        "address_label": "Home",
        "items_json": '[{"product_id": 1, "quantity": 1}]',
    }
    row.update(overrides)
    with pytest.raises(ValueError):
        validate_row(row)
