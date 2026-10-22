SET preserve_insertion_order = false;
SET memory_limit = '8GB';
SET temp_directory = 'D:/logistics-data/curated/tmp';


DROP TABLE IF EXISTS replenishment_policy;

CREATE TABLE replenishment_policy AS
SELECT
    d.current_item_sk,
    d.i_item_id,
    d.warehouse_sk,

    ps.supplier_id,

    pcb.procurement_unit_cost,

    d.avg_daily_outbound_qty,

    /* supplier별 3~10일 deterministic lead time */
    CAST(
        3 + ((ps.supplier_id - 1) % 8)
        AS INTEGER
    ) AS lead_time_days,

    7 AS review_period_days,

    14 AS safety_days,

    /* 14일 수요를 안전재고로 */
    CAST(
        CEIL(
            d.avg_daily_outbound_qty * 14
        )
        AS INTEGER
    ) AS safety_stock_qty,

    /* lead time + safety 기간의 예상 수요 */
    CAST(
        CEIL(
            d.avg_daily_outbound_qty
            * (
                3 + ((ps.supplier_id - 1) % 8)
                + 14
            )
        )
        AS INTEGER
    ) AS reorder_point_qty,

    /* lead time + safety + 14일 운용재고 */
    CAST(
        CEIL(
            d.avg_daily_outbound_qty
            * (
                3 + ((ps.supplier_id - 1) % 8)
                + 14
                + 14
            )
        )
        AS INTEGER
    ) AS target_stock_qty,

    /* 최소 7일치 수요 */
    CAST(
        GREATEST(
            1,
            CEIL(
                d.avg_daily_outbound_qty * 7
            )
        )
        AS INTEGER
    ) AS min_order_qty,

    'CALENDAR_AVG_OUTBOUND_1946D'
        AS demand_basis,

    'BUSINESS_POLICY'
        AS provenance

FROM outbound_demand_profile d

JOIN product_suppliers ps
  ON ps.i_item_sk = d.current_item_sk

JOIN procurement_cost_basis pcb
  ON pcb.i_item_sk = d.current_item_sk;

CHECKPOINT;


/* ============================================================
   VALIDATION
   ============================================================ */

SELECT
    'policy_rows' AS metric,
    COUNT(*) AS value
FROM replenishment_policy

UNION ALL

SELECT
    'distinct_products',
    COUNT(DISTINCT current_item_sk)
FROM replenishment_policy

UNION ALL

SELECT
    'distinct_warehouses',
    COUNT(DISTINCT warehouse_sk)
FROM replenishment_policy

UNION ALL

SELECT
    'duplicate_product_warehouse',
    COUNT(*)
FROM (
    SELECT
        current_item_sk,
        warehouse_sk
    FROM replenishment_policy
    GROUP BY
        current_item_sk,
        warehouse_sk
    HAVING COUNT(*) > 1
)

UNION ALL

SELECT
    'supplier_null',
    COUNT(*) FILTER (
        WHERE supplier_id IS NULL
    )
FROM replenishment_policy

UNION ALL

SELECT
    'cost_null',
    COUNT(*) FILTER (
        WHERE procurement_unit_cost IS NULL
    )
FROM replenishment_policy

UNION ALL

SELECT
    'lead_time_out_of_range',
    COUNT(*) FILTER (
        WHERE lead_time_days NOT BETWEEN 3 AND 10
    )
FROM replenishment_policy

UNION ALL

SELECT
    'safety_stock_nonpositive',
    COUNT(*) FILTER (
        WHERE safety_stock_qty <= 0
    )
FROM replenishment_policy

UNION ALL

SELECT
    'reorder_lt_safety',
    COUNT(*) FILTER (
        WHERE reorder_point_qty < safety_stock_qty
    )
FROM replenishment_policy

UNION ALL

SELECT
    'target_le_reorder',
    COUNT(*) FILTER (
        WHERE target_stock_qty <= reorder_point_qty
    )
FROM replenishment_policy

UNION ALL

SELECT
    'moq_nonpositive',
    COUNT(*) FILTER (
        WHERE min_order_qty <= 0
    )
FROM replenishment_policy;


SELECT
    MIN(lead_time_days) AS min_lead_time,
    MAX(lead_time_days) AS max_lead_time,

    MIN(safety_stock_qty) AS min_safety,
    MEDIAN(safety_stock_qty) AS median_safety,
    MAX(safety_stock_qty) AS max_safety,

    MIN(reorder_point_qty) AS min_reorder,
    MEDIAN(reorder_point_qty) AS median_reorder,
    MAX(reorder_point_qty) AS max_reorder,

    MIN(target_stock_qty) AS min_target,
    MEDIAN(target_stock_qty) AS median_target,
    MAX(target_stock_qty) AS max_target,

    MIN(min_order_qty) AS min_moq,
    MEDIAN(min_order_qty) AS median_moq,
    MAX(min_order_qty) AS max_moq

FROM replenishment_policy;
