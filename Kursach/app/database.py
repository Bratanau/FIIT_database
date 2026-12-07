import os

import psycopg
from psycopg.conninfo import make_conninfo
from psycopg.rows import dict_row


def connection_string() -> str:
    return make_conninfo(
        host=os.getenv("DB_HOST", "localhost"),
        port=os.getenv("DB_PORT", "5432"),
        dbname=os.getenv("DB_NAME", "online_store"),
        user=os.getenv("DB_USER", "online_store_app"),
        password=os.getenv("DB_PASSWORD", ""),
    )


def connect():
    return psycopg.connect(connection_string(), row_factory=dict_row)
