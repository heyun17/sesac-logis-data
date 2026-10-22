from __future__ import annotations

from pathlib import Path
from typing import Sequence

import duckdb
from mysql.connector import MySQLConnection

from db_connection import get_connection


SOURCE_DB = Path(
    r"D:\logistics-data\serving\serving-subset-v2.duckdb"
)

BATCH_SIZE = 5000


TABLES: list[tuple[str, list[str]]] = [
    (
        "products",
        [
            "product_id",
            "source_item_sk",
            "source_item_id",
            "sku",
            "name",
            "category",
            "product_class",
            "current_price",
            "is_active",
        ],
    ),
    (
        "warehouses",
        [
            "warehouse_id",
            "source_warehouse_sk",
            "source_warehouse_id",
            "warehouse_code",
            "name",
            "city",
            "state",
            "zip_code",
            "country",
            "is_active",
        ],
    ),
    (
        "suppliers",
        [
            "supplier_id",
            "supplier_code",
            "supplier_name",
            "source_manufacturer_id",
            "provenance",
        ],
    ),
    (
        "product_suppliers",
        [
            "product_id",
            "supplier_id",
            "procurement_unit_cost",
            "supplier_assignment_basis",
            "cost_basis_source",
            "fallback_observation_count",
            "supplier_provenance",
            "cost_provenance",
        ],
    ),
    (
        "inventory",
        [
            "product_id",
            "warehouse_id",
            "quantity_on_hand",
        ],
    ),
    (
        "replenishment_policies",
        [
            "product_id",
            "warehouse_id",
            "supplier_id",
            "procurement_unit_cost",
            "avg_daily_outbound_qty",
            "lead_time_days",
            "review_period_days",
            "safety_days",
            "safety_stock_qty",
            "reorder_point_qty",
            "target_stock_qty",
            "min_order_qty",
            "demand_basis",
            "policy_version",
            "provenance",
        ],
    ),
    (
        "product_warehouse_metrics",
        [
            "product_id",
            "warehouse_id",
            "outbound_line_count",
            "total_outbound_qty",
            "active_ship_days",
            "avg_daily_outbound_qty",
            "total_return_qty",
            "return_rate",
            "horizon_days",
        ],
    ),
    (
        "sales_orders",
        [
            "sales_order_id",
            "source_channel",
            "source_order_number",
        ],
    ),
    (
        "sales_order_lines",
        [
            "sales_order_line_id",
            "sales_order_id",
            "product_id",
            "warehouse_id",
            "source_item_sk",
            "sold_date",
            "ship_date",
            "quantity",
            "sold_date_provenance",
            "ship_date_provenance",
            "warehouse_provenance",
            "quantity_provenance",
        ],
    ),
    (
        "sales_returns",
        [
            "sales_return_id",
            "sales_order_line_id",
            "warehouse_id",
            "return_date",
            "return_quantity",
            "source_reason_sk",
            "return_reason",
            "return_date_provenance",
            "warehouse_provenance",
            "quantity_provenance",
        ],
    ),
    (
        "purchase_orders",
        [
            "po_id",
            "supplier_id",
            "warehouse_id",
            "po_date",
            "line_count",
            "total_order_qty",
            "total_order_amount",
            "status",
            "provenance",
        ],
    ),
    (
        "purchase_order_lines",
        [
            "po_line_id",
            "po_id",
            "product_id",
            "expected_receipt_date",
            "ordered_quantity",
            "procurement_unit_cost",
            "line_amount",
            "policy_version",
            "provenance",
        ],
    ),
    (
        "inbound_receipts",
        [
            "receipt_id",
            "po_id",
            "receipt_date",
            "line_count",
            "total_received_qty",
            "status",
            "provenance",
        ],
    ),
    (
        "inbound_receipt_lines",
        [
            "receipt_line_id",
            "receipt_id",
            "po_line_id",
            "received_quantity",
            "procurement_unit_cost",
            "line_amount",
            "provenance",
        ],
    ),
    (
        "stock_movements",
        [
            "movement_id",
            "product_id",
            "warehouse_id",
            "movement_date",
            "event_order",
            "movement_type",
            "quantity",
            "quantity_delta",
            "before_quantity",
            "after_quantity",
            "sales_order_line_id",
            "sales_return_id",
            "inbound_receipt_line_id",
            "source_channel",
            "source_order_number",
            "source_item_sk",
            "reference_type",
            "reference_id",
            "reason",
            "provenance",
        ],
    ),
]


def clear_mysql(
    connection: MySQLConnection,
) -> None:
    cursor = connection.cursor()

    try:
        cursor.execute("SET FOREIGN_KEY_CHECKS = 0")

        for table, _ in reversed(TABLES):
            print(
                f"       TRUNCATE {table}",
                flush=True,
            )
            cursor.execute(
                f"TRUNCATE TABLE `{table}`"
            )

        cursor.execute("SET FOREIGN_KEY_CHECKS = 1")
        connection.commit()

    finally:
        cursor.close()


def load_table(
    source: duckdb.DuckDBPyConnection,
    target: MySQLConnection,
    table: str,
    columns: Sequence[str],
) -> tuple[int, int]:
    column_sql = ", ".join(
        f"`{column}`"
        for column in columns
    )

    placeholders = ", ".join(
        ["%s"] * len(columns)
    )

    insert_sql = (
        f"INSERT INTO `{table}` "
        f"({column_sql}) "
        f"VALUES ({placeholders})"
    )

    expected = int(
        source.execute(
            f"SELECT COUNT(*) FROM {table}"
        ).fetchone()[0]
    )

    result = source.execute(
        f"""
        SELECT {", ".join(columns)}
        FROM {table}
        """
    )

    cursor = target.cursor()

    inserted = 0

    try:
        while True:
            rows = result.fetchmany(BATCH_SIZE)

            if not rows:
                break

            cursor.executemany(
                insert_sql,
                rows,
            )

            inserted += len(rows)

            print(
                f"       {inserted:>10,}"
                f" / {expected:>10,}",
                end="\r",
                flush=True,
            )

        target.commit()

    except Exception:
        target.rollback()
        raise

    finally:
        cursor.close()

    print(
        f"       {inserted:>10,}"
        f" / {expected:>10,}  DONE"
    )

    return expected, inserted


def validate_counts(
    source: duckdb.DuckDBPyConnection,
    target: MySQLConnection,
) -> None:
    print()
    print("=" * 74)
    print("MYSQL V2 ROW COUNT VALIDATION")
    print("=" * 74)

    cursor = target.cursor()

    try:
        for table, _ in TABLES:
            expected = int(
                source.execute(
                    f"SELECT COUNT(*) "
                    f"FROM {table}"
                ).fetchone()[0]
            )

            cursor.execute(
                f"SELECT COUNT(*) "
                f"FROM `{table}`"
            )

            actual = int(
                cursor.fetchone()[0]
            )

            status = (
                "OK"
                if expected == actual
                else "FAIL"
            )

            print(
                f"{table:30} "
                f"{actual:>10,} "
                f"/ {expected:>10,}  "
                f"{status}"
            )

            if expected != actual:
                raise RuntimeError(
                    f"{table} row count mismatch: "
                    f"{actual} != {expected}"
                )

    finally:
        cursor.close()


def validate_integrity(
    target: MySQLConnection,
) -> None:
    checks = {
        "negative_inventory": """
            SELECT COUNT(*)
            FROM inventory
            WHERE quantity_on_hand < 0
        """,

        "out_without_sales_line": """
            SELECT COUNT(*)
            FROM stock_movements
            WHERE movement_type = 'OUT'
              AND sales_order_line_id IS NULL
        """,

        "return_without_return": """
            SELECT COUNT(*)
            FROM stock_movements
            WHERE movement_type = 'RETURN_IN'
              AND sales_return_id IS NULL
        """,

        "purchase_without_receipt": """
            SELECT COUNT(*)
            FROM stock_movements
            WHERE movement_type = 'PURCHASE_IN'
              AND inbound_receipt_line_id IS NULL
        """,

        "inventory_product_orphan": """
            SELECT COUNT(*)
            FROM inventory i
            LEFT JOIN products p
              ON p.product_id = i.product_id
            WHERE p.product_id IS NULL
        """,

        "inventory_warehouse_orphan": """
            SELECT COUNT(*)
            FROM inventory i
            LEFT JOIN warehouses w
              ON w.warehouse_id = i.warehouse_id
            WHERE w.warehouse_id IS NULL
        """,
    }

    cursor = target.cursor()

    print()
    print("=" * 74)
    print("MYSQL V2 INTEGRITY CHECK")
    print("=" * 74)

    try:
        for name, sql in checks.items():
            cursor.execute(sql)
            count = int(
                cursor.fetchone()[0]
            )

            status = (
                "OK"
                if count == 0
                else "FAIL"
            )

            print(
                f"{name:34} "
                f"{count:>8,}  "
                f"{status}"
            )

            if count != 0:
                raise RuntimeError(
                    f"{name}: {count}"
                )

    finally:
        cursor.close()


def main() -> None:
    if not SOURCE_DB.exists():
        raise FileNotFoundError(
            f"Serving subset DB가 없습니다: "
            f"{SOURCE_DB}"
        )

    print("=" * 74)
    print("SERVING SUBSET V2 -> MYSQL V2")
    print("=" * 74)
    print(f"SOURCE : {SOURCE_DB}")
    print()

    source = duckdb.connect(
        str(SOURCE_DB),
        read_only=True,
    )

    target = get_connection()

    try:
        print("[01] 기존 MySQL v2 데이터 초기화")
        clear_mysql(target)

        total = len(TABLES)

        for index, (
            table,
            columns,
        ) in enumerate(
            TABLES,
            start=1,
        ):
            print()
            print(
                f"[{index:02d}/{total:02d}] "
                f"{table}"
            )

            load_table(
                source,
                target,
                table,
                columns,
            )

        validate_counts(
            source,
            target,
        )

        validate_integrity(
            target,
        )

        print()
        print("=" * 74)
        print("MYSQL V2 LOAD SUCCESS")
        print("=" * 74)

    finally:
        source.close()
        target.close()


if __name__ == "__main__":
    main()
