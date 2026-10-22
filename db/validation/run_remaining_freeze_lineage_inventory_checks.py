from __future__ import annotations

import os
import sys
import time
from pathlib import Path

import duckdb

CURATED_DB = r"D:\logistics-data\curated\logistics-curated.duckdb"
RAW_DB = r"D:\logistics-data\raw\tpcds-sf100.db"
TEMP_DIR = Path(r"D:\logistics-data\duckdb-temp")
TEMP_DIR.mkdir(parents=True, exist_ok=True)


def timed(label: str, fn):
    print(f"\n=== {label} ===", flush=True)
    t0 = time.perf_counter()
    result = fn()
    elapsed = time.perf_counter() - t0
    print(f"{label} elapsed: {elapsed:.2f}s ({elapsed/60:.2f} min)", flush=True)
    return result, elapsed


def lineage_query(
    canonical_relation: str,
    movement_type: str,
    reference_type: str,
    source_channel: str,
    order_col: str,
    item_col: str,
    date_col: str,
    warehouse_col: str,
    qty_col: str,
) -> str:
    return f"""
WITH
c AS (
    SELECT
        CAST({order_col} AS BIGINT) AS order_number,
        CAST({item_col} AS BIGINT) AS source_item_sk,
        d.d_date AS movement_date,
        CAST({warehouse_col} AS BIGINT) AS warehouse_sk,
        CAST({qty_col} AS BIGINT) AS quantity
    FROM {canonical_relation}
    JOIN raw.date_dim d
      ON d.d_date_sk = {date_col}
),
m AS (
    SELECT
        CAST(source_order_number AS BIGINT) AS order_number,
        CAST(source_item_sk AS BIGINT) AS source_item_sk,
        movement_date,
        CAST(warehouse_sk AS BIGINT) AS warehouse_sk,
        CAST(quantity AS BIGINT) AS quantity
    FROM read_parquet(
        'D:/logistics-data/curated/stock_movements_v2/bucket=*/data_0.parquet',
        hive_partitioning = true
    )
    WHERE movement_type = '{movement_type}'
      AND reference_type = '{reference_type}'
      AND source_channel = '{source_channel}'
),
j AS (
    SELECT
        c.order_number AS c_order,
        c.source_item_sk AS c_item,
        c.movement_date AS c_date,
        c.warehouse_sk AS c_wh,
        c.quantity AS c_qty,
        m.order_number AS m_order,
        m.source_item_sk AS m_item,
        m.movement_date AS m_date,
        m.warehouse_sk AS m_wh,
        m.quantity AS m_qty
    FROM c
    FULL OUTER JOIN m
      ON c.order_number = m.order_number
     AND c.source_item_sk = m.source_item_sk
)
SELECT
    SUM(CASE WHEN c_order IS NOT NULL THEN 1 ELSE 0 END)::BIGINT AS canonical_rows,
    SUM(CASE WHEN m_order IS NOT NULL THEN 1 ELSE 0 END)::BIGINT AS movement_rows,
    SUM(CASE WHEN c_order IS NOT NULL AND m_order IS NULL THEN 1 ELSE 0 END)::BIGINT AS missing_movement,
    SUM(CASE WHEN c_order IS NULL AND m_order IS NOT NULL THEN 1 ELSE 0 END)::BIGINT AS extra_movement,
    SUM(CASE WHEN c_order IS NOT NULL AND m_order IS NOT NULL THEN 1 ELSE 0 END)::BIGINT AS matched_join_rows,
    SUM(
        CASE
            WHEN c_order IS NOT NULL
             AND m_order IS NOT NULL
             AND (
                    c_date IS DISTINCT FROM m_date
                 OR c_wh   IS DISTINCT FROM m_wh
                 OR c_qty  IS DISTINCT FROM m_qty
             )
            THEN 1 ELSE 0
        END
    )::BIGINT AS attribute_mismatch
FROM j;
"""


def main() -> int:
    conn = duckdb.connect(CURATED_DB, read_only=True)
    raw_sql = RAW_DB.replace("'", "''")
    conn.execute(f"ATTACH '{raw_sql}' AS raw (READ_ONLY)")
    conn.execute("PRAGMA threads=8")
    conn.execute("SET preserve_insertion_order=false")
    temp_sql = str(TEMP_DIR).replace("\\", "/").replace("'", "''")
    conn.execute(f"SET temp_directory='{temp_sql}'")

    failures: list[str] = []
    summary: dict[str, int] = {}

    # ------------------------------------------------------------
    # XDM-004: exact Sales Line -> OUT lineage
    # ------------------------------------------------------------
    sales_specs = [
        (
            "CATALOG",
            "canonical_catalog_sales",
            "CATALOG_SALES_LINE",
            "cs_order_number",
            "cs_item_sk",
            "cs_ship_date_sk",
            "cs_warehouse_sk",
            "cs_quantity",
        ),
        (
            "WEB",
            "canonical_web_sales",
            "WEB_SALES_LINE",
            "ws_order_number",
            "ws_item_sk",
            "ws_ship_date_sk",
            "ws_warehouse_sk",
            "ws_quantity",
        ),
    ]

    xdm004_total = 0
    for channel, rel, ref_type, order_col, item_col, date_col, wh_col, qty_col in sales_specs:
        sql = lineage_query(
            rel, "OUT", ref_type, channel,
            order_col, item_col, date_col, wh_col, qty_col
        )
        row, _ = timed(f"XDM-004 {channel}", lambda sql=sql: conn.execute(sql).fetchone())
        canonical_rows, movement_rows, missing, extra, matched, attr = map(int, row)

        expected = canonical_rows
        join_cardinality_error = abs(matched - expected)
        anomalies = missing + extra + join_cardinality_error + attr
        xdm004_total += anomalies

        print(
            f"{channel}: canonical={canonical_rows:,} movement={movement_rows:,} "
            f"missing={missing:,} extra={extra:,} matched={matched:,} "
            f"attribute_mismatch={attr:,} join_cardinality_error={join_cardinality_error:,}",
            flush=True,
        )

    summary["XDM-004"] = xdm004_total
    if xdm004_total != 0:
        failures.append(f"XDM-004={xdm004_total}")

    # ------------------------------------------------------------
    # XDM-005: exact Return Line -> RETURN_IN lineage
    # ------------------------------------------------------------
    return_specs = [
        (
            "CATALOG",
            "canonical_catalog_returns",
            "CATALOG_RETURN_LINE",
            "cr_order_number",
            "cr_item_sk",
            "cr_returned_date_sk",
            "cr_warehouse_sk",
            "cr_return_quantity",
        ),
        (
            "WEB",
            "canonical_web_returns",
            "WEB_RETURN_LINE",
            "wr_order_number",
            "wr_item_sk",
            "wr_returned_date_sk",
            "wr_return_warehouse_sk",
            "wr_return_quantity",
        ),
    ]

    xdm005_total = 0
    for channel, rel, ref_type, order_col, item_col, date_col, wh_col, qty_col in return_specs:
        sql = lineage_query(
            rel, "RETURN_IN", ref_type, channel,
            order_col, item_col, date_col, wh_col, qty_col
        )
        row, _ = timed(f"XDM-005 {channel}", lambda sql=sql: conn.execute(sql).fetchone())
        canonical_rows, movement_rows, missing, extra, matched, attr = map(int, row)

        expected = canonical_rows
        join_cardinality_error = abs(matched - expected)
        anomalies = missing + extra + join_cardinality_error + attr
        xdm005_total += anomalies

        print(
            f"{channel}: canonical={canonical_rows:,} movement={movement_rows:,} "
            f"missing={missing:,} extra={extra:,} matched={matched:,} "
            f"attribute_mismatch={attr:,} join_cardinality_error={join_cardinality_error:,}",
            flush=True,
        )

    summary["XDM-005"] = xdm005_total
    if xdm005_total != 0:
        failures.append(f"XDM-005={xdm005_total}")

    # ------------------------------------------------------------
    # XDM-006 and INV-006: bucket-by-bucket exact validation.
    # ------------------------------------------------------------
    xdm006_total = 0
    inv006_total = 0

    print("\n=== XDM-006 + INV-006, 64 buckets ===", flush=True)
    bucket_started = time.perf_counter()

    for bucket in range(64):
        movement_path = (
            f"D:/logistics-data/curated/stock_movements_v2/"
            f"bucket={bucket}/data_0.parquet"
        )
        receipt_path = (
            f"D:/logistics-data/curated/inbound_receipt_lines_v2/"
            f"bucket={bucket}/data_0.parquet"
        )

        q_xdm006 = f"""
WITH
r AS (
    SELECT
        receipt_line_id,
        po_line_id,
        receipt_id,
        po_id,
        current_item_sk,
        warehouse_sk,
        receipt_date,
        received_quantity
    FROM read_parquet('{receipt_path}', hive_partitioning = true)
),
m AS (
    SELECT
        reference_id AS receipt_line_id,
        receipt_id,
        po_id,
        current_item_sk,
        warehouse_sk,
        movement_date,
        quantity
    FROM read_parquet('{movement_path}', hive_partitioning = true)
    WHERE movement_type = 'PURCHASE_IN'
      AND reference_type = 'INBOUND_RECEIPT_LINE'
      AND source_channel = 'PROCUREMENT'
),
j AS (
    SELECT
        r.receipt_line_id AS r_id,
        r.receipt_id AS r_receipt_id,
        r.po_id AS r_po_id,
        r.current_item_sk AS r_item,
        r.warehouse_sk AS r_wh,
        r.receipt_date AS r_date,
        r.received_quantity AS r_qty,
        m.receipt_line_id AS m_id,
        m.receipt_id AS m_receipt_id,
        m.po_id AS m_po_id,
        m.current_item_sk AS m_item,
        m.warehouse_sk AS m_wh,
        m.movement_date AS m_date,
        m.quantity AS m_qty
    FROM r
    FULL OUTER JOIN m
      ON r.receipt_line_id = m.receipt_line_id
)
SELECT
    SUM(CASE WHEN r_id IS NOT NULL AND m_id IS NULL THEN 1 ELSE 0 END)::BIGINT
  + SUM(CASE WHEN r_id IS NULL AND m_id IS NOT NULL THEN 1 ELSE 0 END)::BIGINT
  + ABS(
        SUM(CASE WHEN r_id IS NOT NULL AND m_id IS NOT NULL THEN 1 ELSE 0 END)
        - SUM(CASE WHEN r_id IS NOT NULL THEN 1 ELSE 0 END)
    )::BIGINT
  + SUM(
        CASE
            WHEN r_id IS NOT NULL
             AND m_id IS NOT NULL
             AND (
                    r_receipt_id IS DISTINCT FROM m_receipt_id
                 OR r_po_id      IS DISTINCT FROM m_po_id
                 OR r_item       IS DISTINCT FROM m_item
                 OR r_wh         IS DISTINCT FROM m_wh
                 OR r_date       IS DISTINCT FROM m_date
                 OR r_qty        IS DISTINCT FROM m_qty
             )
            THEN 1 ELSE 0
        END
    )::BIGINT AS anomalies
FROM j;
"""

        q_inv006 = f"""
WITH ordered AS (
    SELECT
        current_item_sk,
        warehouse_sk,
        movement_date,
        event_order,
        movement_id,
        SUM(quantity_delta) OVER (
            PARTITION BY current_item_sk, warehouse_sk
            ORDER BY movement_date, event_order, movement_id
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS running_quantity
    FROM read_parquet('{movement_path}', hive_partitioning = true)
)
SELECT COUNT(*)::BIGINT
FROM ordered
WHERE running_quantity < 0;
"""

        t0 = time.perf_counter()
        x = int(conn.execute(q_xdm006).fetchone()[0] or 0)
        y = int(conn.execute(q_inv006).fetchone()[0] or 0)
        xdm006_total += x
        inv006_total += y
        print(
            f"bucket {bucket:02d}/63 | XDM-006={x} INV-006={y} | "
            f"{time.perf_counter() - t0:.2f}s",
            flush=True,
        )

    print(
        f"64-bucket elapsed: {time.perf_counter() - bucket_started:.2f}s",
        flush=True,
    )

    summary["XDM-006"] = xdm006_total
    summary["INV-006"] = inv006_total
    if xdm006_total != 0:
        failures.append(f"XDM-006={xdm006_total}")
    if inv006_total != 0:
        failures.append(f"INV-006={inv006_total}")

    # ------------------------------------------------------------
    # INV-008: Generator ending vs operational inventory exact pair comparison.
    # ------------------------------------------------------------
    q_inv008 = """
WITH e AS (
    SELECT
        current_item_sk,
        warehouse_sk,
        ending_inventory_qty
    FROM read_parquet(
        'D:/logistics-data/curated/ending_inventory_v2/bucket_*.parquet'
    )
),
i AS (
    SELECT
        current_item_sk,
        warehouse_sk,
        quantity_on_hand
    FROM inventory_v2
),
j AS (
    SELECT
        e.current_item_sk AS e_item,
        e.warehouse_sk AS e_wh,
        e.ending_inventory_qty AS e_qty,
        i.current_item_sk AS i_item,
        i.warehouse_sk AS i_wh,
        i.quantity_on_hand AS i_qty
    FROM e
    FULL OUTER JOIN i
      ON e.current_item_sk = i.current_item_sk
     AND e.warehouse_sk = i.warehouse_sk
)
SELECT
    SUM(
        CASE
            WHEN e_item IS NULL
              OR i_item IS NULL
              OR e_qty IS DISTINCT FROM i_qty
            THEN 1 ELSE 0
        END
    )::BIGINT
FROM j;
"""
    row, _ = timed("INV-008", lambda: conn.execute(q_inv008).fetchone())
    inv008 = int(row[0] or 0)
    summary["INV-008"] = inv008
    if inv008 != 0:
        failures.append(f"INV-008={inv008}")

    conn.close()

    print("\n=== FINAL REMAINING FREEZE CHECKS ===")
    for key in ["XDM-004", "XDM-005", "XDM-006", "INV-006", "INV-008"]:
        print(f"{key}={summary[key]}")

    if failures:
        print("\nRESULT: FAIL")
        print(" / ".join(failures))
        return 1

    print("\nRESULT: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
