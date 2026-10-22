-- Data Freeze v1
-- Domain: inbound receipts
-- STATUS: IMPLEMENTED
-- Cost: HIGH (104.7M receipt lines joined once to 104.7M PO lines + 1.53M policy rows)

WITH po_lines AS (
    SELECT *
    FROM read_parquet(
        'D:/logistics-data/curated/purchase_order_lines_v2/bucket=*/data_*.parquet',
        hive_partitioning = true
    )
), receipt_lines AS (
    SELECT *
    FROM read_parquet(
        'D:/logistics-data/curated/inbound_receipt_lines_v2/bucket=*/data_*.parquet',
        hive_partitioning = true
    )
), line_summary AS (
    SELECT
        COUNT(*)::HUGEINT AS line_count,
        COALESCE(SUM(r.received_quantity), 0)::HUGEINT AS total_received_qty,
        SUM(CASE WHEN r.received_quantity IS NULL OR r.received_quantity <= 0 THEN 1 ELSE 0 END)::HUGEINT AS invalid_qty,
        SUM(CASE WHEN p.po_line_id IS NULL THEN 1 ELSE 0 END)::HUGEINT AS missing_po_line,
        SUM(CASE WHEN p.po_line_id IS NOT NULL AND r.current_item_sk <> p.current_item_sk THEN 1 ELSE 0 END)::HUGEINT AS product_mismatch,
        SUM(CASE WHEN p.po_line_id IS NOT NULL AND r.warehouse_sk <> p.warehouse_sk THEN 1 ELSE 0 END)::HUGEINT AS warehouse_mismatch,
        SUM(CASE WHEN p.po_line_id IS NOT NULL AND (r.supplier_id <> p.supplier_id OR r.po_id <> p.po_id) THEN 1 ELSE 0 END)::HUGEINT AS supplier_po_mismatch,
        SUM(CASE WHEN p.po_line_id IS NOT NULL AND r.received_quantity > p.ordered_quantity THEN 1 ELSE 0 END)::HUGEINT AS over_received,
        SUM(CASE
                WHEN p.po_line_id IS NOT NULL
                 AND (
                      r.receipt_date <> p.expected_receipt_date
                      OR rp.current_item_sk IS NULL
                      OR DATE_DIFF('day', p.po_date, r.receipt_date) <> rp.lead_time_days
                 )
                THEN 1 ELSE 0
            END)::HUGEINT AS lead_time_violation,
        SUM(CASE WHEN r.receipt_line_id <> r.po_line_id THEN 1 ELSE 0 END)::HUGEINT AS receipt_po_line_identity_mismatch
    FROM receipt_lines r
    LEFT JOIN po_lines p
      ON p.po_line_id = r.po_line_id
    LEFT JOIN replenishment_policy rp
      ON rp.current_item_sk = r.current_item_sk
     AND rp.warehouse_sk = r.warehouse_sk
), header_summary AS (
    SELECT
        COUNT(*)::HUGEINT AS header_count,
        SUM(CASE WHEN p.po_id IS NULL THEN 1 ELSE 0 END)::HUGEINT AS missing_po,
        SUM(CASE
                WHEN p.po_id IS NOT NULL
                 AND (r.supplier_id <> p.supplier_id OR r.warehouse_sk <> p.warehouse_sk)
                THEN 1 ELSE 0
            END)::HUGEINT AS header_relation_mismatch,
        SUM(CASE
                WHEN p.po_id IS NOT NULL AND r.total_received_qty <> p.total_order_qty
                THEN 1 ELSE 0
            END)::HUGEINT AS completed_qty_mismatch,
        SUM(CASE WHEN p.po_id IS NOT NULL AND r.receipt_date < p.po_date THEN 1 ELSE 0 END)::HUGEINT AS receipt_before_po
    FROM inbound_receipts_v2 r
    LEFT JOIN purchase_orders_v2 p
      ON p.po_id = r.po_id
)
SELECT 'RCV-001' AS check_id, invalid_qty AS actual_value, 'receipt quantity NULL/non-positive' AS detail FROM line_summary
UNION ALL SELECT 'RCV-002', missing_po, 'receipt header without purchase order' FROM header_summary
UNION ALL SELECT 'RCV-003', missing_po_line, 'receipt line without PO line' FROM line_summary
UNION ALL SELECT 'RCV-004', product_mismatch, 'receipt product differs from PO line product' FROM line_summary
UNION ALL SELECT 'RCV-005', warehouse_mismatch + header_relation_mismatch, 'receipt warehouse differs from PO destination' FROM line_summary CROSS JOIN header_summary
UNION ALL SELECT 'RCV-006', supplier_po_mismatch + header_relation_mismatch, 'receipt supplier/PO relation inconsistent' FROM line_summary CROSS JOIN header_summary
UNION ALL SELECT 'RCV-007', over_received, 'received quantity exceeds ordered quantity' FROM line_summary
UNION ALL SELECT 'RCV-008', completed_qty_mismatch, 'header received quantity differs from ordered quantity' FROM header_summary
UNION ALL SELECT 'RCV-009', receipt_before_po, 'receipt date before PO date' FROM header_summary
UNION ALL SELECT 'RCV-010', lead_time_violation, 'receipt date differs from expected/frozen lead-time policy' FROM line_summary
UNION ALL SELECT 'RCV-011', header_count, 'inbound_receipts_v2 headers' FROM header_summary
UNION ALL SELECT 'RCV-012', line_count, 'inbound_receipt_lines_v2 rows' FROM line_summary
UNION ALL SELECT 'RCV-013', total_received_qty, 'sum(received_quantity)' FROM line_summary
UNION ALL SELECT 'RCV-014', receipt_po_line_identity_mismatch, 'receipt_line_id must equal po_line_id in frozen 1:1 model' FROM line_summary;
