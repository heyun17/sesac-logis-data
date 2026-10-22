-- Data Freeze v1
-- Domain: purchase orders
-- STATUS: IMPLEMENTED
-- Cost: MEDIUM/HIGH (104.7M PO-line Parquet scan with small-dimension joins)
-- PO-007, PO-008 and PO-013 deep checks are implemented in run_historical_reconstruction_deep_check_all.py.

WITH po_lines AS (
    SELECT *
    FROM read_parquet(
        'D:/logistics-data/curated/purchase_order_lines_v2/bucket=*/data_*.parquet',
        hive_partitioning = true
    )
), line_summary AS (
    SELECT
        COUNT(*)::HUGEINT AS line_count,
        COALESCE(SUM(p.ordered_quantity), 0)::HUGEINT AS total_ordered_qty,
        SUM(CASE WHEN p.ordered_quantity IS NULL OR p.ordered_quantity <= 0 THEN 1 ELSE 0 END)::HUGEINT AS invalid_qty,
        SUM(CASE WHEN p.procurement_unit_cost IS NULL OR p.procurement_unit_cost <= 0 THEN 1 ELSE 0 END)::HUGEINT AS invalid_cost,
        SUM(CASE WHEN i.i_item_sk IS NULL THEN 1 ELSE 0 END)::HUGEINT AS product_orphan,
        SUM(CASE WHEN s.supplier_id IS NULL THEN 1 ELSE 0 END)::HUGEINT AS supplier_orphan,
        SUM(CASE WHEN w.w_warehouse_sk IS NULL THEN 1 ELSE 0 END)::HUGEINT AS warehouse_orphan,
        SUM(CASE WHEN ps.i_item_sk IS NULL THEN 1 ELSE 0 END)::HUGEINT AS invalid_product_supplier,
        SUM(CASE
                WHEN rp.current_item_sk IS NULL OR rp.min_order_qty IS NULL OR rp.min_order_qty <= 0
                  OR MOD(p.ordered_quantity, rp.min_order_qty) <> 0
                THEN 1 ELSE 0
            END)::HUGEINT AS moq_violation,
        SUM(CASE WHEN p.provenance IS NULL OR TRIM(p.provenance) = '' THEN 1 ELSE 0 END)::HUGEINT AS line_provenance_missing
    FROM po_lines p
    LEFT JOIN raw.item i
      ON i.i_item_sk = p.current_item_sk
    LEFT JOIN suppliers s
      ON s.supplier_id = p.supplier_id
    LEFT JOIN raw.warehouse w
      ON w.w_warehouse_sk = p.warehouse_sk
    LEFT JOIN product_suppliers ps
      ON ps.i_item_sk = p.current_item_sk
     AND ps.supplier_id = p.supplier_id
    LEFT JOIN replenishment_policy rp
      ON rp.current_item_sk = p.current_item_sk
     AND rp.warehouse_sk = p.warehouse_sk
), header_summary AS (
    SELECT
        COUNT(*)::HUGEINT AS header_count,
        SUM(CASE WHEN provenance IS NULL OR TRIM(provenance) = '' THEN 1 ELSE 0 END)::HUGEINT AS header_provenance_missing
    FROM purchase_orders_v2
)
SELECT 'PO-001' AS check_id, invalid_qty AS actual_value, 'PO line ordered quantity NULL/non-positive' AS detail FROM line_summary
UNION ALL SELECT 'PO-002', invalid_cost, 'PO line procurement cost NULL/non-positive' FROM line_summary
UNION ALL SELECT 'PO-003', product_orphan, 'PO line current_item_sk absent from raw.item' FROM line_summary
UNION ALL SELECT 'PO-004', supplier_orphan, 'PO line supplier absent from suppliers' FROM line_summary
UNION ALL SELECT 'PO-005', warehouse_orphan, 'PO line warehouse absent from raw.warehouse' FROM line_summary
UNION ALL SELECT 'PO-006', invalid_product_supplier, 'PO line supplier is not the frozen supplier for the product' FROM line_summary
UNION ALL SELECT 'PO-009', moq_violation, 'ordered_quantity is not a multiple of frozen min_order_qty' FROM line_summary
UNION ALL SELECT 'PO-010', line_provenance_missing + header_provenance_missing, 'missing PO header/line provenance' FROM line_summary CROSS JOIN header_summary
UNION ALL SELECT 'PO-011', header_count, 'purchase_orders_v2 headers' FROM header_summary
UNION ALL SELECT 'PO-012', line_count, 'purchase_order_lines_v2 rows' FROM line_summary
UNION ALL SELECT 'PO-014', total_ordered_qty, 'sum(ordered_quantity)' FROM line_summary;
