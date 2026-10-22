-- Data Freeze v1
-- Domain: inventory ledger
-- STATUS: IMPLEMENTED
-- Cost: HIGH (one 343.8M-row group-by to 1.53M product×warehouse pairs + simple source totals)
-- Exact XDM-004..006 / INV-006 / INV-008 checks are implemented in run_remaining_freeze_lineage_inventory_checks.py.

WITH ledger_by_pair AS (
    SELECT
        current_item_sk,
        warehouse_sk,
        SUM(quantity_delta)::HUGEINT AS ledger_ending_qty,
        SUM(CASE WHEN movement_type = 'OPENING_BALANCE' THEN quantity ELSE 0 END)::HUGEINT AS opening_qty,
        SUM(CASE WHEN movement_type = 'RETURN_IN' THEN quantity ELSE 0 END)::HUGEINT AS return_qty,
        SUM(CASE WHEN movement_type = 'PURCHASE_IN' THEN quantity ELSE 0 END)::HUGEINT AS purchase_qty,
        SUM(CASE WHEN movement_type = 'OUT' THEN quantity ELSE 0 END)::HUGEINT AS outbound_qty
    FROM read_parquet(
        'D:/logistics-data/curated/stock_movements_v2/bucket=*/data_*.parquet',
        hive_partitioning = true
    )
    GROUP BY current_item_sk, warehouse_sk
), movement_totals AS (
    SELECT
        COALESCE(SUM(opening_qty), 0)::HUGEINT AS opening_qty,
        COALESCE(SUM(return_qty), 0)::HUGEINT AS return_qty,
        COALESCE(SUM(purchase_qty), 0)::HUGEINT AS purchase_qty,
        COALESCE(SUM(outbound_qty), 0)::HUGEINT AS outbound_qty
    FROM ledger_by_pair
), inventory_summary AS (
    SELECT
        COUNT(*)::HUGEINT AS inventory_rows,
        SUM(CASE WHEN quantity_on_hand IS NULL THEN 1 ELSE 0 END)::HUGEINT AS null_quantity,
        SUM(CASE WHEN quantity_on_hand < 0 THEN 1 ELSE 0 END)::HUGEINT AS negative_quantity,
        COALESCE(SUM(quantity_on_hand), 0)::HUGEINT AS inventory_total
    FROM inventory_v2
), inventory_duplicates AS (
    SELECT COUNT(*)::HUGEINT AS duplicate_pair_count
    FROM (
        SELECT current_item_sk, warehouse_sk
        FROM inventory_v2
        GROUP BY current_item_sk, warehouse_sk
        HAVING COUNT(*) > 1
    ) d
), ledger_compare AS (
    SELECT COUNT(*)::HUGEINT AS mismatch_pairs
    FROM inventory_v2 i
    FULL OUTER JOIN ledger_by_pair l
      ON l.current_item_sk = i.current_item_sk
     AND l.warehouse_sk = i.warehouse_sk
    WHERE i.current_item_sk IS NULL
       OR l.current_item_sk IS NULL
       OR i.quantity_on_hand <> l.ledger_ending_qty
), canonical_outbound AS (
    SELECT (
        COALESCE((SELECT SUM(cs_quantity)::HUGEINT FROM canonical_catalog_sales), 0)
      + COALESCE((SELECT SUM(ws_quantity)::HUGEINT FROM canonical_web_sales), 0)
    )::HUGEINT AS qty
), canonical_return AS (
    SELECT (
        COALESCE((SELECT SUM(cr_return_quantity)::HUGEINT FROM canonical_catalog_returns), 0)
      + COALESCE((SELECT SUM(wr_return_quantity)::HUGEINT FROM canonical_web_returns), 0)
    )::HUGEINT AS qty
), receipt_total AS (
    SELECT COALESCE(SUM(received_quantity), 0)::HUGEINT AS qty
    FROM read_parquet(
        'D:/logistics-data/curated/inbound_receipt_lines_v2/bucket=*/data_*.parquet',
        hive_partitioning = true
    )
), all_totals AS (
    SELECT
        m.opening_qty,
        m.return_qty,
        m.purchase_qty,
        m.outbound_qty,
        i.inventory_total,
        o.qty AS canonical_outbound_qty,
        r.qty AS canonical_return_qty,
        rc.qty AS receipt_qty
    FROM movement_totals m
    CROSS JOIN inventory_summary i
    CROSS JOIN canonical_outbound o
    CROSS JOIN canonical_return r
    CROSS JOIN receipt_total rc
)
SELECT 'XDM-001' AS check_id, ABS(canonical_outbound_qty - outbound_qty)::HUGEINT AS actual_value, 'canonical outbound quantity vs OUT movement quantity' AS detail FROM all_totals
UNION ALL SELECT 'XDM-002', ABS(canonical_return_qty - return_qty)::HUGEINT, 'canonical return quantity vs RETURN_IN movement quantity' FROM all_totals
UNION ALL SELECT 'XDM-003', ABS(receipt_qty - purchase_qty)::HUGEINT, 'receipt quantity vs PURCHASE_IN movement quantity' FROM all_totals
UNION ALL SELECT 'INV-001', inventory_rows, 'inventory_v2 rows' FROM inventory_summary
UNION ALL SELECT 'INV-002', duplicate_pair_count, 'duplicate inventory product×warehouse pairs' FROM inventory_duplicates
UNION ALL SELECT 'INV-003', null_quantity, 'inventory quantity NULL rows' FROM inventory_summary
UNION ALL SELECT 'INV-004', negative_quantity, 'inventory quantity negative rows' FROM inventory_summary
UNION ALL SELECT 'INV-005', mismatch_pairs, 'ledger ending quantity differs from inventory_v2 by pair' FROM ledger_compare
UNION ALL SELECT 'INV-007', inventory_total, 'sum(inventory_v2.quantity_on_hand)' FROM inventory_summary
UNION ALL SELECT 'INV-009', ABS((opening_qty + return_qty + purchase_qty - outbound_qty) - inventory_total)::HUGEINT, 'opening + returns + purchases - outbound = ending inventory' FROM all_totals;
