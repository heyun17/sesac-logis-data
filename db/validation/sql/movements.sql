-- Data Freeze v1
-- Domain: stock movements
-- STATUS: IMPLEMENTED
-- Cost: HIGH (single 343.8M movement scan with tiny dimension joins)
-- A global DISTINCT movement_id check is omitted because it requires an additional full 343.8M-row distinct pass.

WITH movement_summary AS (
    SELECT
        COUNT(*)::HUGEINT AS row_count,
        SUM(CASE WHEN m.movement_type NOT IN ('OPENING_BALANCE','RETURN_IN','PURCHASE_IN','OUT') OR m.movement_type IS NULL THEN 1 ELSE 0 END)::HUGEINT AS undefined_type,
        SUM(CASE WHEN m.movement_type = 'OUT' AND (m.quantity_delta IS NULL OR m.quantity_delta >= 0) THEN 1 ELSE 0 END)::HUGEINT AS out_bad_delta,
        SUM(CASE WHEN m.movement_type = 'RETURN_IN' AND (m.quantity_delta IS NULL OR m.quantity_delta <= 0) THEN 1 ELSE 0 END)::HUGEINT AS return_bad_delta,
        SUM(CASE WHEN m.movement_type = 'PURCHASE_IN' AND (m.quantity_delta IS NULL OR m.quantity_delta <= 0) THEN 1 ELSE 0 END)::HUGEINT AS purchase_bad_delta,
        SUM(CASE WHEN m.movement_type = 'OPENING_BALANCE' AND (m.quantity IS NULL OR m.quantity < 0) THEN 1 ELSE 0 END)::HUGEINT AS opening_bad_quantity,
        SUM(CASE
                WHEN m.movement_type = 'OUT'
                 AND (
                      m.source_channel NOT IN ('CATALOG','WEB')
                      OR m.source_order_number IS NULL
                      OR m.source_item_sk IS NULL
                      OR (m.source_channel = 'CATALOG' AND m.reference_type <> 'CATALOG_SALES_LINE')
                      OR (m.source_channel = 'WEB' AND m.reference_type <> 'WEB_SALES_LINE')
                 )
                THEN 1 ELSE 0
            END)::HUGEINT AS out_without_evidence,
        SUM(CASE
                WHEN m.movement_type = 'RETURN_IN'
                 AND (
                      m.source_channel NOT IN ('CATALOG','WEB')
                      OR m.source_order_number IS NULL
                      OR m.source_item_sk IS NULL
                      OR (m.source_channel = 'CATALOG' AND m.reference_type <> 'CATALOG_RETURN_LINE')
                      OR (m.source_channel = 'WEB' AND m.reference_type <> 'WEB_RETURN_LINE')
                 )
                THEN 1 ELSE 0
            END)::HUGEINT AS return_without_evidence,
        SUM(CASE
                WHEN m.movement_type = 'PURCHASE_IN'
                 AND (
                      m.source_channel <> 'PROCUREMENT'
                      OR m.reference_type <> 'INBOUND_RECEIPT_LINE'
                      OR m.reference_id IS NULL
                      OR m.po_id IS NULL
                      OR m.receipt_id IS NULL
                 )
                THEN 1 ELSE 0
            END)::HUGEINT AS purchase_without_evidence,
        SUM(CASE WHEN i.i_item_sk IS NULL THEN 1 ELSE 0 END)::HUGEINT AS product_orphan,
        SUM(CASE WHEN w.w_warehouse_sk IS NULL THEN 1 ELSE 0 END)::HUGEINT AS warehouse_orphan,
        SUM(CASE WHEN m.movement_type = 'PURCHASE_IN' THEN 1 ELSE 0 END)::HUGEINT AS purchase_in_rows,
        COALESCE(SUM(CASE WHEN m.movement_type = 'PURCHASE_IN' THEN m.quantity ELSE 0 END), 0)::HUGEINT AS purchase_in_qty
    FROM read_parquet(
        'D:/logistics-data/curated/stock_movements_v2/bucket=*/data_*.parquet',
        hive_partitioning = true
    ) m
    LEFT JOIN raw.item i
      ON i.i_item_sk = m.current_item_sk
    LEFT JOIN raw.warehouse w
      ON w.w_warehouse_sk = m.warehouse_sk
)
SELECT 'MOV-001' AS check_id, undefined_type AS actual_value, 'undefined movement_type rows' AS detail FROM movement_summary
UNION ALL SELECT 'MOV-002', out_bad_delta, 'OUT rows with non-negative/NULL quantity_delta' FROM movement_summary
UNION ALL SELECT 'MOV-003', return_bad_delta, 'RETURN_IN rows with non-positive/NULL quantity_delta' FROM movement_summary
UNION ALL SELECT 'MOV-004', purchase_bad_delta, 'PURCHASE_IN rows with non-positive/NULL quantity_delta' FROM movement_summary
UNION ALL SELECT 'MOV-005', opening_bad_quantity, 'OPENING_BALANCE rows with negative/NULL quantity' FROM movement_summary
UNION ALL SELECT 'MOV-006', out_without_evidence, 'OUT rows missing Catalog/Web line evidence metadata' FROM movement_summary
UNION ALL SELECT 'MOV-007', return_without_evidence, 'RETURN_IN rows missing Catalog/Web return-line evidence metadata' FROM movement_summary
UNION ALL SELECT 'MOV-008', purchase_without_evidence, 'PURCHASE_IN rows missing receipt/PO evidence metadata' FROM movement_summary
UNION ALL SELECT 'MOV-009', product_orphan, 'movement current_item_sk absent from raw.item' FROM movement_summary
UNION ALL SELECT 'MOV-010', warehouse_orphan, 'movement warehouse absent from raw.warehouse' FROM movement_summary
UNION ALL SELECT 'MOV-011', row_count, 'stock_movements_v2 rows' FROM movement_summary
UNION ALL SELECT 'MOV-013', purchase_in_rows, 'PURCHASE_IN rows' FROM movement_summary
UNION ALL SELECT 'MOV-014', purchase_in_qty, 'sum(PURCHASE_IN quantity)' FROM movement_summary;
