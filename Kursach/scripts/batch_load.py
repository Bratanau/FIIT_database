"""Validated, resumable CSV ingestion using one savepoint per input row."""

import argparse
import csv
import itertools
import json
import os
import re
import sys
from pathlib import Path
from typing import Any

import psycopg
from psycopg.conninfo import make_conninfo
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb


EMAIL_PATTERN = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")


def build_conninfo() -> str:
    return make_conninfo(
        host=os.getenv("DB_HOST", "localhost"),
        port=os.getenv("DB_PORT", "5432"),
        dbname=os.getenv("DB_NAME", "online_store"),
        user=os.getenv("DB_USER", "online_store_app"),
        password=os.getenv("DB_PASSWORD", ""),
    )


def validate_row(row: dict[str, str]) -> tuple[str, str, int, list[dict[str, int]]]:
    reference = row.get("external_reference", "").strip()
    email = row.get("customer_email", "").strip().lower()
    label = row.get("address_label", "").strip()
    if not reference or len(reference) > 100:
        raise ValueError("external_reference must contain 1..100 characters")
    if not EMAIL_PATTERN.fullmatch(email):
        raise ValueError("customer_email is not a valid email address")
    if not label:
        raise ValueError("address_label is required")
    try:
        items: Any = json.loads(row.get("items_json", ""))
    except json.JSONDecodeError as error:
        raise ValueError("items_json must contain a valid JSON array") from error
    if not isinstance(items, list) or not 1 <= len(items) <= 100:
        raise ValueError("items_json must contain 1..100 order items")
    seen: set[int] = set()
    clean_items: list[dict[str, int]] = []
    for item in items:
        if not isinstance(item, dict):
            raise ValueError("each order item must be a JSON object")
        product_id = item.get("product_id")
        quantity = item.get("quantity")
        if (
            isinstance(product_id, bool)
            or not isinstance(product_id, int)
            or product_id <= 0
        ):
            raise ValueError("product_id must be a positive integer")
        if isinstance(quantity, bool) or not isinstance(quantity, int) or quantity <= 0:
            raise ValueError("quantity must be a positive integer")
        if product_id in seen:
            raise ValueError("duplicate product IDs must be combined")
        seen.add(product_id)
        clean_items.append({"product_id": product_id, "quantity": quantity})
    return reference, email, len(label), clean_items


def load_file(input_path: Path, rejects_path: Path, batch_size: int) -> tuple[int, int]:
    accepted = 0
    rejected = 0
    with (
        psycopg.connect(build_conninfo(), row_factory=dict_row) as connection,
        input_path.open("r", encoding="utf-8-sig", newline="") as source,
        rejects_path.open("w", encoding="utf-8", newline="") as reject_file,
    ):
        reader = csv.DictReader(source)
        required = {"external_reference", "customer_email", "address_label", "items_json"}
        if not reader.fieldnames or not required.issubset(reader.fieldnames):
            raise ValueError(f"CSV headers must include: {', '.join(sorted(required))}")

        rejects = csv.DictWriter(reject_file, fieldnames=["line_number", "reason", *reader.fieldnames])
        rejects.writeheader()
        line_number = 2
        while rows := list(itertools.islice(reader, batch_size)):
            with connection.transaction():
                for row in rows:
                    try:
                        reference, email, _, items = validate_row(row)
                        with connection.transaction():
                            customer = connection.execute(
                                "SELECT customer_id FROM customers WHERE email = %s",
                                (email,),
                            ).fetchone()
                            if customer is None:
                                raise ValueError(f"customer {email} does not exist")
                            address = connection.execute(
                                """
                                SELECT address_id
                                FROM customer_addresses
                                WHERE customer_id = %s AND label = %s
                                ORDER BY is_default DESC, address_id
                                LIMIT 1
                                """,
                                (customer["customer_id"], row["address_label"].strip()),
                            ).fetchone()
                            if address is None:
                                raise ValueError(
                                    f"address {row['address_label']!r} does not exist for customer"
                                )
                            connection.execute(
                                "SELECT place_order(%s, %s, %s, %s, clock_timestamp())",
                                (
                                    customer["customer_id"],
                                    address["address_id"],
                                    Jsonb(items),
                                    reference,
                                ),
                            )
                        accepted += 1
                    except (ValueError, psycopg.Error) as error:
                        rejected += 1
                        reason = (
                            error.diag.message_primary
                            if isinstance(error, psycopg.Error) and error.diag
                            else str(error)
                        )
                        rejects.writerow(
                            {"line_number": line_number, "reason": reason, **(row or {})}
                        )
                    line_number += 1
        connection.commit()
    return accepted, rejected


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path, help="CSV file with one order per row")
    parser.add_argument(
        "--rejects",
        type=Path,
        default=Path("batch_rejects.csv"),
        help="destination CSV for invalid rows",
    )
    parser.add_argument("--batch-size", type=int, default=100)
    args = parser.parse_args()
    if args.batch_size < 1:
        parser.error("--batch-size must be positive")

    accepted, rejected = load_file(args.input, args.rejects, args.batch_size)
    print(f"Accepted: {accepted}; rejected: {rejected}; rejects file: {args.rejects}")
    return 0 if rejected == 0 else 2


if __name__ == "__main__":
    sys.exit(main())
