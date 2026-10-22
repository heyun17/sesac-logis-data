-- Data Freeze v1
-- Deep check: historical reconstruction, bucket 0 only
-- Purpose:
--   OPN-005  Recompute opening inventory from the frozen policy and the first lead-time window.
--   PO-007   Detect purchase events created when projected ending stock was not below reorder point.
--   PO-008   Recompute MOQ-rounded purchase quantity and compare with generated backfill.
--   PO-013-B0  Check duplicate po_line_id inside bucket 0 only.
--
-- This is a bounded validation pass over 1/64 of the reconstruction data.
-- If this passes and runtime is acceptable, run the same logic over all 64 buckets.

ATTACH 'D:/logistics-data/raw/tpcds-sf100.db' AS raw (READ_ONLY);

WITH
opening_actual AS (
    SELECT
        current_item_sk,
        warehouse_sk,
        movement_date AS opening_date,
        quantity AS opening_quantity
    FROM read_parquet(
        'D:/logistics-data/curated/stock_movements_v2/bucket=0/data_0.parquet',
        hive_partitioning = true
    )
    WHERE movement_type = 'OPENING_BALANCE'
),
event_daily AS (
    SELECT
        e.current_item_sk,
        e.warehouse_sk,
        d.d_date AS event_date,
        CAST(ROUND(COALESCE(e.outbound_qty, 0)) AS BIGINT) AS outbound_qty,
        CAST(ROUND(COALESCE(e.return_qty, 0)) AS BIGINT) AS return_qty
    FROM read_parquet(
        'D:/logistics-data/curated/procurement_event_flow_v2/bucket=0/data_0.parquet',
        hive_partitioning = true
    ) e
    JOIN raw.date_dim d
      ON d.d_date_sk = e.event_date_sk
),
first_window AS (
    SELECT
        e.current_item_sk,
        e.warehouse_sk,
        e.event_date,
        e.outbound_qty,
        e.return_qty,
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
        GREATEST(MAX(cumulative_net_demand), 0)::BIGINT AS max_cumulative_net_demand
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
    FROM read_parquet(
        'D:/logistics-data/curated/procurement_backfill_lines_v2/bucket_00.parquet'
    )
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
        (opening_quantity + prior_net_delta)::BIGINT AS start_on_hand,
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
),
po_line_dup_bucket0 AS (
    SELECT COUNT(*)::BIGINT AS duplicate_ids
    FROM (
        SELECT po_line_id
        FROM read_parquet(
            'D:/logistics-data/curated/purchase_order_lines_v2/bucket=0/data_0.parquet',
            hive_partitioning = true
        )
        GROUP BY po_line_id
        HAVING COUNT(*) > 1
    ) d
)
SELECT
    'OPN-005' AS check_id,
    SUM(CASE WHEN opening_quantity <> expected_opening_quantity THEN 1 ELSE 0 END)::BIGINT AS actual_value,
    'bucket 0: opening-policy recalculation mismatch' AS detail
FROM opening_check

UNION ALL

SELECT
    'PO-007',
    SUM(
        CASE
            WHEN purchase_qty > 0
             AND projected_end_before_purchase >= reorder_point_qty
            THEN 1 ELSE 0
        END
    )::BIGINT,
    'bucket 0: purchase generated without reorder condition'
FROM replay_expected

UNION ALL

SELECT
    'PO-008',
    SUM(CASE WHEN purchase_qty <> expected_purchase_qty THEN 1 ELSE 0 END)::BIGINT,
    'bucket 0: generated purchase quantity differs from deterministic formula'
FROM replay_expected

UNION ALL

SELECT
    'PO-013-B0',
    duplicate_ids,
    'bucket 0 only: duplicate po_line_id'
FROM po_line_dup_bucket0;
