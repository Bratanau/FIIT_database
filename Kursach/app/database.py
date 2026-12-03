import os
from contextlib import contextmanager
from typing import Any, Iterator

import psycopg
from psycopg.conninfo import make_conninfo
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool


def connection_string() -> str:
    return make_conninfo(
        host=os.getenv("DB_HOST", "localhost"),
        port=os.getenv("DB_PORT", "5432"),
        dbname=os.getenv("DB_NAME", "online_store"),
        user=os.getenv("DB_USER", "online_store_app"),
        password=os.getenv("DB_PASSWORD", ""),
    )


def create_pool() -> ConnectionPool:
    return ConnectionPool(
        conninfo=connection_string(),
        min_size=1,
        max_size=int(os.getenv("DB_POOL_SIZE", "10")),
        kwargs={"row_factory": dict_row},
        open=False,
    )


@contextmanager
def transaction(pool: ConnectionPool) -> Iterator[psycopg.Connection[Any]]:
    with pool.connection() as connection:
        with connection.transaction():
            yield connection
