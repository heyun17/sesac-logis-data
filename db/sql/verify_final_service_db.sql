-- ============================================================
-- SESAC Logistics - Final Service DB Validation
-- Target: MySQL 8.x / sesac-db
-- Mode: READ ONLY
--
-- Notes:
-- - stock_change_requests / alert_rules are expected operational tables.
-- - ADJUST is expected for manual Web/LLM stock changes in Schema v2.
-- - This script never INSERTs, UPDATEs, DELETEs, or changes schema.
-- ============================================================


-- ------------------------------------------------------------
-- 1. Connection target
-- ------------------------------------------------------------
SELECT
    DATABASE() AS database_name,
    VERSION() AS mysql_version,
    @@hostname AS server_hostname,
    @@port AS server_port;


-- ------------------------------------------------------------
-- 2. Expected core + operational tables
-- ------------------------------------------------------------
WITH expected_tables AS (
    SELECT 'products' AS table_name
    UNION ALL SELECT 'warehouses'
    UNION ALL SELECT 'suppliers'
    UNION ALL SELECT 'product_suppliers'
    UNION ALL SELECT 'inventory'
    UNION ALL SELECT 'replenishment_policies'
    UNION ALL SELECT 'product_warehouse_metrics'
    UNION ALL SELECT 'sales_orders'
    UNION ALL SELECT 'sales_order_lines'
    UNION ALL SELECT 'sales_returns'
    UNION ALL SELECT 'purchase_orders'
    UNION ALL SELECT 'purchase_order_lines'
    UNION ALL SELECT 'inbound_receipts'
    UNION ALL SELECT 'inbound_receipt_lines'
    UNION ALL SELECT 'stock_movements'
    UNION ALL SELECT 'stock_change_requests'
    UNION ALL SELECT 'alert_rules'
)
SELECT
    e.table_name,
    CASE
        WHEN t.TABLE_NAME IS NULL THEN 'MISSING'
        ELSE 'PRESENT'
    END AS status,
    t.ENGINE AS engine,
    t.TABLE_ROWS AS approx_rows,
    ROUND(
        (COALESCE(t.DATA_LENGTH, 0) + COALESCE(t.INDEX_LENGTH, 0))
        / 1024 / 1024,
        2
    ) AS size_mib
FROM expected_tables e
LEFT JOIN information_schema.TABLES t
  ON t.TABLE_SCHEMA = DATABASE()
 AND t.TABLE_NAME = e.table_name
ORDER BY e.table_name;


-- ------------------------------------------------------------
-- 3. Service DB total size
-- ------------------------------------------------------------
SELECT
    ROUND(
        SUM(DATA_LENGTH + INDEX_LENGTH) / 1024 / 1024,
        2
    ) AS database_size_mib
FROM information_schema.TABLES
WHERE TABLE_SCHEMA = DATABASE();


-- ------------------------------------------------------------
-- 4. Exact operational row counts
-- ------------------------------------------------------------
SELECT 'products' AS table_name, COUNT(*) AS row_count
FROM products

UNION ALL

SELECT 'warehouses', COUNT(*)
FROM warehouses

UNION ALL

SELECT 'inventory', COUNT(*)
FROM inventory

UNION ALL

SELECT 'stock_movements', COUNT(*)
FROM stock_movements;


-- ------------------------------------------------------------
-- 5. Inventory integrity
-- Expected: 0 negative rows
-- ------------------------------------------------------------
SELECT
    COUNT(*) AS negative_inventory_rows
FROM inventory
WHERE quantity_on_hand < 0;


-- ------------------------------------------------------------
-- 6. Core FK/orphan checks
-- Expected: all 0
-- ------------------------------------------------------------
SELECT
    'inventory_missing_product' AS check_name,
    COUNT(*) AS error_count
FROM inventory i
LEFT JOIN products p
  ON p.product_id = i.product_id
WHERE p.product_id IS NULL

UNION ALL

SELECT
    'inventory_missing_warehouse',
    COUNT(*)
FROM inventory i
LEFT JOIN warehouses w
  ON w.warehouse_id = i.warehouse_id
WHERE w.warehouse_id IS NULL

UNION ALL

SELECT
    'movement_missing_product',
    COUNT(*)
FROM stock_movements sm
LEFT JOIN products p
  ON p.product_id = sm.product_id
WHERE p.product_id IS NULL

UNION ALL

SELECT
    'movement_missing_warehouse',
    COUNT(*)
FROM stock_movements sm
LEFT JOIN warehouses w
  ON w.warehouse_id = sm.warehouse_id
WHERE w.warehouse_id IS NULL;


-- ------------------------------------------------------------
-- 7. Movement type distribution
-- ADJUST is valid/expected in the live Schema v2 service DB.
-- ------------------------------------------------------------
SELECT
    movement_type,
    COUNT(*) AS movement_count,
    COALESCE(SUM(quantity_delta), 0) AS net_quantity_delta
FROM stock_movements
GROUP BY movement_type
ORDER BY movement_count DESC;


-- ------------------------------------------------------------
-- 8. ADJUST provenance / source classification
--
-- WEB_MANUAL : Web manual IN/OUT
-- LLM_ACTION : approved LLM/MCP IN/OUT
-- Other/null : general adjustment or historical/non-live source
-- ------------------------------------------------------------
SELECT
    COALESCE(NULLIF(reference_type, ''), '(NULL/EMPTY)') AS reference_type,
    COUNT(*) AS adjust_count,
    SUM(CASE WHEN quantity_delta > 0 THEN 1 ELSE 0 END) AS positive_count,
    SUM(CASE WHEN quantity_delta < 0 THEN 1 ELSE 0 END) AS negative_count,
    SUM(CASE WHEN quantity_delta = 0 THEN 1 ELSE 0 END) AS zero_count
FROM stock_movements
WHERE movement_type = 'ADJUST'
GROUP BY COALESCE(NULLIF(reference_type, ''), '(NULL/EMPTY)')
ORDER BY adjust_count DESC;


-- ------------------------------------------------------------
-- 9. Trusted live ADJUST consistency
--
-- For WEB_MANUAL / LLM_ACTION:
-- before + delta must equal after.
-- Expected: 0 inconsistent rows.
-- ------------------------------------------------------------
SELECT
    COUNT(*) AS inconsistent_live_adjust_rows
FROM stock_movements
WHERE movement_type = 'ADJUST'
  AND reference_type IN ('WEB_MANUAL', 'LLM_ACTION')
  AND (
      before_quantity IS NULL
      OR after_quantity IS NULL
      OR after_quantity <> before_quantity + quantity_delta
  );


-- ------------------------------------------------------------
-- 10. Operational support-table schema
--
-- These tables are expected to be newer than the original v2 dump.
-- Their existence is NOT treated as drift/error.
-- ------------------------------------------------------------
SELECT
    TABLE_NAME,
    COLUMN_NAME,
    COLUMN_TYPE,
    IS_NULLABLE,
    COLUMN_KEY
FROM information_schema.COLUMNS
WHERE TABLE_SCHEMA = DATABASE()
  AND TABLE_NAME IN (
      'stock_change_requests',
      'alert_rules'
  )
ORDER BY
    TABLE_NAME,
    ORDINAL_POSITION;


-- ------------------------------------------------------------
-- 11. Relevant indexes
-- ------------------------------------------------------------
SELECT
    TABLE_NAME,
    INDEX_NAME,
    NON_UNIQUE,
    SEQ_IN_INDEX,
    COLUMN_NAME
FROM information_schema.STATISTICS
WHERE TABLE_SCHEMA = DATABASE()
  AND TABLE_NAME IN (
      'products',
      'inventory',
      'stock_movements',
      'stock_change_requests',
      'alert_rules'
  )
ORDER BY
    TABLE_NAME,
    INDEX_NAME,
    SEQ_IN_INDEX;


-- ------------------------------------------------------------
-- 12. Stored Procedure deployment state
--
-- Operational write procedures sp_stock_in/sp_stock_out
-- must NOT be deployed.
--
-- Expected production procedure:
-- sp_inventory_replenishment_status (READ ONLY)
-- ------------------------------------------------------------
SELECT
    ROUTINE_NAME,
    ROUTINE_TYPE,
    SQL_DATA_ACCESS,
    SECURITY_TYPE,
    CREATED,
    LAST_ALTERED
FROM information_schema.ROUTINES
WHERE ROUTINE_SCHEMA = DATABASE()
  AND ROUTINE_NAME IN (
      'sp_inventory_replenishment_status',
      'sp_stock_in',
      'sp_stock_out'
  )
ORDER BY ROUTINE_NAME;


-- ------------------------------------------------------------
-- 13. Final Procedure policy check
--
-- Expected:
-- read_procedure_installed = 1
-- prohibited_write_procedures = 0
-- ------------------------------------------------------------
SELECT
    SUM(
        CASE
            WHEN ROUTINE_NAME = 'sp_inventory_replenishment_status'
            THEN 1 ELSE 0
        END
    ) AS read_procedure_installed,

    SUM(
        CASE
            WHEN ROUTINE_NAME IN ('sp_stock_in', 'sp_stock_out')
            THEN 1 ELSE 0
        END
    ) AS prohibited_write_procedures
FROM information_schema.ROUTINES
WHERE ROUTINE_SCHEMA = DATABASE()
  AND ROUTINE_NAME IN (
      'sp_inventory_replenishment_status',
      'sp_stock_in',
      'sp_stock_out'
  );
