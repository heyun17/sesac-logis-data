-- Data Freeze v1
-- Domain: historical reconstruction policy
-- STATUS: IMPLEMENTED
-- Cost: LOW (1.53M-row policy table)
-- Formula frozen on 2026-10-20:
--   safety_stock_qty = CEIL(avg_daily_outbound_qty * 14)
--   reorder_point_qty = CEIL(avg_daily_outbound_qty * (lead_time_days + 14))
--   target_stock_qty = CEIL(avg_daily_outbound_qty * (lead_time_days + 14 + 14))
--   min_order_qty = GREATEST(1, CEIL(avg_daily_outbound_qty * 7))
--   review_period_days = 7, safety_days = 14

WITH policy_summary AS (
    SELECT
        COUNT(*)::HUGEINT AS row_count,
        SUM(CASE WHEN safety_stock_qty IS NULL OR safety_stock_qty < 0 THEN 1 ELSE 0 END)::HUGEINT AS invalid_safety,
        SUM(CASE WHEN reorder_point_qty IS NULL OR reorder_point_qty < safety_stock_qty THEN 1 ELSE 0 END)::HUGEINT AS invalid_reorder,
        SUM(CASE WHEN target_stock_qty IS NULL OR target_stock_qty < reorder_point_qty THEN 1 ELSE 0 END)::HUGEINT AS invalid_target,
        SUM(CASE
                WHEN min_order_qty IS NULL OR min_order_qty <= 0
                  OR min_order_qty <> GREATEST(1, CAST(CEIL(avg_daily_outbound_qty * 7) AS BIGINT))
                THEN 1 ELSE 0
            END)::HUGEINT AS invalid_moq,
        SUM(CASE WHEN lead_time_days IS NULL OR lead_time_days NOT BETWEEN 3 AND 10 THEN 1 ELSE 0 END)::HUGEINT AS invalid_lead_time,
        SUM(CASE WHEN review_period_days <> 7 OR safety_days <> 14 OR review_period_days IS NULL OR safety_days IS NULL THEN 1 ELSE 0 END)::HUGEINT AS invalid_review_or_safety_days,
        SUM(CASE
                WHEN safety_stock_qty <> CAST(CEIL(avg_daily_outbound_qty * 14) AS BIGINT)
                  OR safety_stock_qty IS NULL
                THEN 1 ELSE 0
            END)::HUGEINT AS safety_recalc_mismatch,
        SUM(CASE
                WHEN reorder_point_qty <> CAST(CEIL(avg_daily_outbound_qty * (lead_time_days + 14)) AS BIGINT)
                  OR reorder_point_qty IS NULL
                THEN 1 ELSE 0
            END)::HUGEINT AS reorder_recalc_mismatch,
        SUM(CASE
                WHEN target_stock_qty <> CAST(CEIL(avg_daily_outbound_qty * (lead_time_days + 14 + 14)) AS BIGINT)
                  OR target_stock_qty IS NULL
                THEN 1 ELSE 0
            END)::HUGEINT AS target_recalc_mismatch,
        SUM(CASE WHEN provenance IS NULL OR TRIM(provenance) = '' THEN 1 ELSE 0 END)::HUGEINT AS provenance_missing
    FROM replenishment_policy
), duplicate_pairs AS (
    SELECT COUNT(*)::HUGEINT AS duplicate_pair_count
    FROM (
        SELECT current_item_sk, warehouse_sk
        FROM replenishment_policy
        GROUP BY current_item_sk, warehouse_sk
        HAVING COUNT(*) > 1
    ) d
)
SELECT 'RPL-001' AS check_id, row_count AS actual_value, 'historical reconstruction policy rows' AS detail FROM policy_summary
UNION ALL SELECT 'RPL-002', duplicate_pair_count, 'duplicate product×warehouse pairs' FROM duplicate_pairs
UNION ALL SELECT 'RPL-003', invalid_safety, 'invalid safety_stock_qty rows' FROM policy_summary
UNION ALL SELECT 'RPL-004', invalid_reorder, 'reorder point below safety stock or NULL' FROM policy_summary
UNION ALL SELECT 'RPL-005', invalid_target, 'target below reorder point or NULL' FROM policy_summary
UNION ALL SELECT 'RPL-006', invalid_moq, 'MOQ invalid or differs from frozen 7-day formula' FROM policy_summary
UNION ALL SELECT 'RPL-007', invalid_lead_time, 'lead_time_days outside 3..10' FROM policy_summary
UNION ALL SELECT 'RPL-008', invalid_review_or_safety_days, 'review_period_days must be 7 and safety_days must be 14' FROM policy_summary
UNION ALL SELECT 'RPL-009', safety_recalc_mismatch, 'safety-stock formula mismatch' FROM policy_summary
UNION ALL SELECT 'RPL-010', reorder_recalc_mismatch, 'reorder-point formula mismatch' FROM policy_summary
UNION ALL SELECT 'RPL-011', target_recalc_mismatch, 'target-stock formula mismatch' FROM policy_summary
UNION ALL SELECT 'RPL-012', provenance_missing, 'missing policy provenance' FROM policy_summary;
