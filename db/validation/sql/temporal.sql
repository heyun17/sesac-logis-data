-- Data Freeze v1
-- Domain: temporal causality
-- STATUS: IMPLEMENTED
-- Cost: MEDIUM/HIGH (date maxima + one stock-movement date scan)
-- This file contains the retained Data Freeze temporal-causality checks.

WITH max_date_key AS (
    SELECT GREATEST(
        COALESCE((SELECT MAX(cs_ship_date_sk) FROM canonical_catalog_sales), 0),
        COALESCE((SELECT MAX(ws_ship_date_sk) FROM canonical_web_sales), 0),
        COALESCE((SELECT MAX(cr_returned_date_sk) FROM canonical_catalog_returns), 0),
        COALESCE((SELECT MAX(wr_returned_date_sk) FROM canonical_web_returns), 0)
    )::BIGINT AS date_sk
), horizon AS (
    SELECT d.d_date AS horizon_end
    FROM raw.date_dim d
    JOIN max_date_key k ON k.date_sk = d.d_date_sk
), movement_summary AS (
    SELECT
        MIN(CASE WHEN m.movement_type = 'OPENING_BALANCE' THEN m.movement_date END) AS opening_start,
        SUM(CASE WHEN m.movement_date IS NULL THEN 1 ELSE 0 END)::HUGEINT AS null_movement_date,
        SUM(CASE WHEN m.movement_date > h.horizon_end THEN 1 ELSE 0 END)::HUGEINT AS movement_after_horizon
    FROM read_parquet(
        'D:/logistics-data/curated/stock_movements_v2/bucket=*/data_*.parquet',
        hive_partitioning = true
    ) m
    CROSS JOIN horizon h
), header_summary AS (
    SELECT
        SUM(CASE WHEN r.receipt_date < p.po_date THEN 1 ELSE 0 END)::HUGEINT AS po_after_receipt,
        SUM(CASE
                WHEN p.po_date IS NULL OR p.expected_receipt_date IS NULL OR r.receipt_date IS NULL
                THEN 1 ELSE 0
            END)::HUGEINT AS null_generated_dates,
        SUM(CASE WHEN p.po_date < m.opening_start THEN 1 ELSE 0 END)::HUGEINT AS po_before_opening,
        SUM(CASE WHEN r.receipt_date > h.horizon_end THEN 1 ELSE 0 END)::HUGEINT AS receipt_after_horizon,
        SUM(CASE WHEN p.expected_receipt_date > h.horizon_end THEN 1 ELSE 0 END)::HUGEINT AS outstanding_after_horizon
    FROM inbound_receipts_v2 r
    JOIN purchase_orders_v2 p ON p.po_id = r.po_id
    CROSS JOIN movement_summary m
    CROSS JOIN horizon h
)
SELECT 'TIM-003' AS check_id, po_after_receipt AS actual_value, 'PO date later than receipt date' AS detail FROM header_summary
UNION ALL SELECT 'TIM-005', null_generated_dates + null_movement_date, 'required generated PO/receipt/movement date is NULL' FROM header_summary CROSS JOIN movement_summary
UNION ALL SELECT 'TIM-006', po_before_opening, 'PO date before opening/reconstruction horizon' FROM header_summary
UNION ALL SELECT 'TIM-007', movement_after_horizon + receipt_after_horizon, 'movement/receipt after observed reconstruction horizon' FROM movement_summary CROSS JOIN header_summary
UNION ALL SELECT 'TIM-008', outstanding_after_horizon, 'expected receipt after declared reconstruction end' FROM header_summary;
