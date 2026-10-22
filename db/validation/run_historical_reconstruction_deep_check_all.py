from __future__ import annotations

import argparse
import sys
import time

import duckdb


def parse_args():
    p = argparse.ArgumentParser(
        description="Run exact 64-bucket deep validation for historical reconstruction."
    )
    p.add_argument(
        "--curated-db",
        default=r"D:\logistics-data\curated\logistics-curated.duckdb",
    )
    p.add_argument(
        "--raw-db",
        default=r"D:\logistics-data\raw\tpcds-sf100.db",
    )
    return p.parse_args()


def bucket_sql(bucket: int) -> str:
    event_path = (
        f"D:/logistics-data/curated/procurement_event_flow_v2/"
        f"bucket={bucket}/data_0.parquet"
    )
    movement_path = (
        f"D:/logistics-data/curated/stock_movements_v2/"
        f"bucket={bucket}/data_0.parquet"
    )
    backfill_path = (
        f"D:/logistics-data/curated/procurement_backfill_lines_v2/"
        f"bucket_{bucket:02d}.parquet"
    )

    return f"""
WITH
opening_actual AS (
    SELECT
        current_item_sk,
        warehouse_sk,
        movement_date AS opening_date,
        quantity AS opening_quantity
    FROM read_parquet('{movement_path}', hive_partitioning = true)
    WHERE movement_type = 'OPENING_BALANCE'
),
event_daily AS (
    SELECT
        e.current_item_sk,
        e.warehouse_sk,
        d.d_date AS event_date,
        CAST(ROUND(COALESCE(e.outbound_qty, 0)) AS BIGINT) AS outbound_qty,
        CAST(ROUND(COALESCE(e.return_qty, 0)) AS BIGINT) AS return_qty
    FROM read_parquet('{event_path}', hive_partitioning = true) e
    JOIN raw.date_dim d
      ON d.d_date_sk = e.event_date_sk
),
first_window AS (
    SELECT
        e.current_item_sk,
        e.warehouse_sk,
        e.event_date,
        SUM(e.outbound_qty - e.return_qty) OVER (
            PARTITION BY e.current_item_sk, e.warehouse_sk
            ORDER BY e.event_date
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS cumulative_net_demand
    FROM event_daily e
    JOIN opening_actual o
      ON o.current_item_sk = e.current_item_sk
     AND o.warehouse_sk = e.warehouse_sk
    JOIN replenishment_policy rp
      ON rp.current_item_sk = e.current_item_sk
     AND rp.warehouse_sk = e.warehouse_sk
    WHERE e.event_date >= o.opening_date
      AND e.event_date < o.opening_date + rp.lead_time_days
),
first_window_max AS (
    SELECT
        current_item_sk,
        warehouse_sk,
        GREATEST(MAX(cumulative_net_demand), 0)::BIGINT
            AS max_cumulative_net_demand
    FROM first_window
    GROUP BY current_item_sk, warehouse_sk
),
opening_check AS (
    SELECT
        o.current_item_sk,
        o.warehouse_sk,
        o.opening_quantity,
        GREATEST(
            CAST(rp.target_stock_qty AS BIGINT),
            CAST(rp.reorder_point_qty AS BIGINT)
              + COALESCE(f.max_cumulative_net_demand, 0)
        )::BIGINT AS expected_opening_quantity
    FROM opening_actual o
    JOIN replenishment_policy rp
      ON rp.current_item_sk = o.current_item_sk
     AND rp.warehouse_sk = o.warehouse_sk
    LEFT JOIN first_window_max f
      ON f.current_item_sk = o.current_item_sk
     AND f.warehouse_sk = o.warehouse_sk
),
purchase_daily AS (
    SELECT
        current_item_sk,
        warehouse_sk,
        receipt_date AS event_date,
        SUM(quantity)::BIGINT AS purchase_qty
    FROM read_parquet('{backfill_path}')
    GROUP BY current_item_sk, warehouse_sk, receipt_date
),
timeline AS (
    SELECT
        COALESCE(e.current_item_sk, p.current_item_sk) AS current_item_sk,
        COALESCE(e.warehouse_sk, p.warehouse_sk) AS warehouse_sk,
        COALESCE(e.event_date, p.event_date) AS event_date,
        COALESCE(e.outbound_qty, 0)::BIGINT AS outbound_qty,
        COALESCE(e.return_qty, 0)::BIGINT AS return_qty,
        COALESCE(p.purchase_qty, 0)::BIGINT AS purchase_qty
    FROM event_daily e
    FULL OUTER JOIN purchase_daily p
      ON p.current_item_sk = e.current_item_sk
     AND p.warehouse_sk = e.warehouse_sk
     AND p.event_date = e.event_date
),
timeline_with_prior AS (
    SELECT
        t.*,
        o.opening_quantity,
        rp.reorder_point_qty,
        rp.target_stock_qty,
        rp.min_order_qty,
        COALESCE(
            SUM(t.return_qty + t.purchase_qty - t.outbound_qty) OVER (
                PARTITION BY t.current_item_sk, t.warehouse_sk
                ORDER BY t.event_date
                ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
            ),
            0
        )::BIGINT AS prior_net_delta
    FROM timeline t
    JOIN opening_actual o
      ON o.current_item_sk = t.current_item_sk
     AND o.warehouse_sk = t.warehouse_sk
    JOIN replenishment_policy rp
      ON rp.current_item_sk = t.current_item_sk
     AND rp.warehouse_sk = t.warehouse_sk
),
replay AS (
    SELECT
        *,
        (
            opening_quantity
            + prior_net_delta
            + return_qty
            - outbound_qty
        )::BIGINT AS projected_end_before_purchase
    FROM timeline_with_prior
),
replay_expected AS (
    SELECT
        *,
        CASE
            WHEN projected_end_before_purchase < reorder_point_qty
            THEN (
                CEIL(
                    (target_stock_qty - projected_end_before_purchase)::DOUBLE
                    / min_order_qty
                ) * min_order_qty
            )::BIGINT
            ELSE 0::BIGINT
        END AS expected_purchase_qty
    FROM replay
)
SELECT
    SUM(
        CASE
            WHEN opening_quantity <> expected_opening_quantity
            THEN 1 ELSE 0
        END
    )::BIGINT AS opn_005,
    (
        SELECT SUM(
            CASE
                WHEN purchase_qty > 0
                 AND projected_end_before_purchase >= reorder_point_qty
                THEN 1 ELSE 0
            END
        )::BIGINT
        FROM replay_expected
    ) AS po_007,
    (
        SELECT SUM(
            CASE
                WHEN purchase_qty <> expected_purchase_qty
                THEN 1 ELSE 0
            END
        )::BIGINT
        FROM replay_expected
    ) AS po_008
FROM opening_check;
"""


def main() -> int:
    args = parse_args()
    raw_sql = args.raw_db.replace("'", "''")

    conn = duckdb.connect(args.curated_db, read_only=True)
    conn.execute(f"ATTACH '{raw_sql}' AS raw (READ_ONLY)")

    totals = {"OPN-005": 0, "PO-007": 0, "PO-008": 0}
    started = time.perf_counter()

    try:
        print("=== 64-bucket historical reconstruction deep validation ===")
        for bucket in range(64):
            t0 = time.perf_counter()
            opn_005, po_007, po_008 = conn.execute(bucket_sql(bucket)).fetchone()
            opn_005 = int(opn_005 or 0)
            po_007 = int(po_007 or 0)
            po_008 = int(po_008 or 0)

            totals["OPN-005"] += opn_005
            totals["PO-007"] += po_007
            totals["PO-008"] += po_008

            elapsed = time.perf_counter() - t0
            print(
                f"bucket {bucket:02d}/63 | "
                f"OPN-005={opn_005} PO-007={po_007} PO-008={po_008} | "
                f"{elapsed:.2f}s"
            )

        print("\n=== Global po_line_id uniqueness ===")
        t0 = time.perf_counter()
        po_013 = conn.execute(
            """
            SELECT
                COUNT(*) - COUNT(DISTINCT po_line_id)
            FROM read_parquet(
                'D:/logistics-data/curated/purchase_order_lines_v2/bucket=*/data_0.parquet',
                hive_partitioning = true
            )
            """
        ).fetchone()[0]
        po_013 = int(po_013 or 0)
        print(f"PO-013={po_013} | {time.perf_counter() - t0:.2f}s")

    finally:
        conn.close()

    total_elapsed = time.perf_counter() - started

    print("\n=== FINAL ===")
    print(f"OPN-005={totals['OPN-005']}")
    print(f"PO-007={totals['PO-007']}")
    print(f"PO-008={totals['PO-008']}")
    print(f"PO-013={po_013}")
    print(f"elapsed={total_elapsed:.2f}s ({total_elapsed / 60:.2f} min)")

    failed = (
        totals["OPN-005"] != 0
        or totals["PO-007"] != 0
        or totals["PO-008"] != 0
        or po_013 != 0
    )
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
