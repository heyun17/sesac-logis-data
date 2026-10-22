-- Data Freeze v1
-- Domain: opening inventory
-- STATUS: IMPLEMENTED
-- Cost: MEDIUM (predicate scan of stock_movements_v2 Parquet)
-- OPN-005 exact policy replay is implemented in run_historical_reconstruction_deep_check_all.py.

WITH opening AS (
    SELECT current_item_sk, warehouse_sk, quantity, provenance
    FROM read_parquet(
        'D:/logistics-data/curated/stock_movements_v2/bucket=*/data_*.parquet',
        hive_partitioning = true
    )
    WHERE movement_type = 'OPENING_BALANCE'
), summary AS (
    SELECT
        COUNT(*)::HUGEINT AS row_count,
        SUM(CASE WHEN quantity IS NULL THEN 1 ELSE 0 END)::HUGEINT AS null_quantity,
        SUM(CASE WHEN quantity < 0 THEN 1 ELSE 0 END)::HUGEINT AS negative_quantity,
        SUM(CASE WHEN provenance IS NULL OR TRIM(provenance) = '' THEN 1 ELSE 0 END)::HUGEINT AS provenance_missing
    FROM opening
), duplicate_pairs AS (
    SELECT COUNT(*)::HUGEINT AS duplicate_pair_count
    FROM (
        SELECT current_item_sk, warehouse_sk
        FROM opening
        GROUP BY current_item_sk, warehouse_sk
        HAVING COUNT(*) > 1
    ) d
)
SELECT 'OPN-001' AS check_id, row_count AS actual_value, 'OPENING_BALANCE movement rows' AS detail FROM summary
UNION ALL SELECT 'OPN-002', duplicate_pair_count, 'duplicate opening product×warehouse pairs' FROM duplicate_pairs
UNION ALL SELECT 'OPN-003', null_quantity, 'opening quantity NULL rows' FROM summary
UNION ALL SELECT 'OPN-004', negative_quantity, 'opening quantity negative rows' FROM summary
UNION ALL SELECT 'OPN-007', provenance_missing, 'opening provenance missing rows' FROM summary;
