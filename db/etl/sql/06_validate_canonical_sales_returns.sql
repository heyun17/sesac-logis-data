SET preserve_insertion_order = false;
SET memory_limit = '8GB';
SET temp_directory = 'D:/logistics-data/curated/tmp';

ATTACH 'D:/logistics-data/raw/tpcds-sf100.db' AS raw (READ_ONLY);


/* ============================================================
   1. CATALOG SALES
   ============================================================ */

CREATE OR REPLACE TEMP TABLE check_catalog_sales AS
SELECT
    COUNT(*) AS total_rows,

    COUNT(*) FILTER (
        WHERE s.cs_sold_date_sk IS NULL
    ) AS sold_date_null,

    COUNT(*) FILTER (
        WHERE s.cs_ship_date_sk IS NULL
    ) AS ship_date_null,

    COUNT(*) FILTER (
        WHERE s.cs_warehouse_sk IS NULL
    ) AS warehouse_null,

    COUNT(*) FILTER (
        WHERE s.cs_quantity IS NULL
    ) AS quantity_null,

    COUNT(*) FILTER (
        WHERE s.cs_warehouse_sk NOT BETWEEN 1 AND 15
    ) AS warehouse_out_of_range,

    COUNT(*) FILTER (
        WHERE s.cs_quantity NOT BETWEEN 1 AND 100
    ) AS quantity_out_of_range,

    COUNT(*) FILTER (
        WHERE sold.d_date IS NULL
           OR ship.d_date IS NULL
    ) AS date_dim_missing,

    COUNT(*) FILTER (
        WHERE sold.d_date IS NOT NULL
          AND ship.d_date IS NOT NULL
          AND DATE_DIFF(
              'day',
              sold.d_date,
              ship.d_date
          ) NOT BETWEEN 2 AND 90
    ) AS ship_lag_violation

FROM canonical_catalog_sales s

LEFT JOIN raw.date_dim sold
  ON sold.d_date_sk = s.cs_sold_date_sk

LEFT JOIN raw.date_dim ship
  ON ship.d_date_sk = s.cs_ship_date_sk;


/* ============================================================
   2. WEB SALES
   ============================================================ */

CREATE OR REPLACE TEMP TABLE check_web_sales AS
SELECT
    COUNT(*) AS total_rows,

    COUNT(*) FILTER (
        WHERE s.ws_sold_date_sk IS NULL
    ) AS sold_date_null,

    COUNT(*) FILTER (
        WHERE s.ws_ship_date_sk IS NULL
    ) AS ship_date_null,

    COUNT(*) FILTER (
        WHERE s.ws_warehouse_sk IS NULL
    ) AS warehouse_null,

    COUNT(*) FILTER (
        WHERE s.ws_quantity IS NULL
    ) AS quantity_null,

    COUNT(*) FILTER (
        WHERE s.ws_warehouse_sk NOT BETWEEN 1 AND 15
    ) AS warehouse_out_of_range,

    COUNT(*) FILTER (
        WHERE s.ws_quantity NOT BETWEEN 1 AND 100
    ) AS quantity_out_of_range,

    COUNT(*) FILTER (
        WHERE sold.d_date IS NULL
           OR ship.d_date IS NULL
    ) AS date_dim_missing,

    COUNT(*) FILTER (
        WHERE sold.d_date IS NOT NULL
          AND ship.d_date IS NOT NULL
          AND DATE_DIFF(
              'day',
              sold.d_date,
              ship.d_date
          ) NOT BETWEEN 1 AND 120
    ) AS ship_lag_violation

FROM canonical_web_sales s

LEFT JOIN raw.date_dim sold
  ON sold.d_date_sk = s.ws_sold_date_sk

LEFT JOIN raw.date_dim ship
  ON ship.d_date_sk = s.ws_ship_date_sk;


/* ============================================================
   3. CATALOG RETURNS
   ============================================================ */

CREATE OR REPLACE TEMP TABLE check_catalog_returns AS
SELECT
    COUNT(*) AS total_rows,

    COUNT(*) FILTER (
        WHERE r.cr_returned_date_sk IS NULL
    ) AS return_date_null,

    COUNT(*) FILTER (
        WHERE r.cr_return_quantity IS NULL
    ) AS return_quantity_null,

    COUNT(*) FILTER (
        WHERE r.cr_warehouse_sk IS NULL
    ) AS return_warehouse_null,

    COUNT(*) FILTER (
        WHERE r.cr_return_quantity NOT BETWEEN 1 AND 100
    ) AS return_quantity_out_of_range,

    COUNT(*) FILTER (
        WHERE r.cr_warehouse_sk NOT BETWEEN 1 AND 15
    ) AS return_warehouse_out_of_range,

    COUNT(*) FILTER (
        WHERE s.cs_order_number IS NULL
    ) AS orphan_return,

    COUNT(*) FILTER (
        WHERE s.cs_order_number IS NOT NULL
          AND r.cr_return_quantity > s.cs_quantity
    ) AS return_gt_sale,

    COUNT(*) FILTER (
        WHERE ret.d_date IS NULL
           OR ship.d_date IS NULL
    ) AS date_dim_missing,

    COUNT(*) FILTER (
        WHERE ret.d_date IS NOT NULL
          AND ship.d_date IS NOT NULL
          AND DATE_DIFF(
              'day',
              ship.d_date,
              ret.d_date
          ) NOT BETWEEN 4 AND 180
    ) AS return_lag_violation

FROM canonical_catalog_returns r

LEFT JOIN canonical_catalog_sales s
  ON s.cs_order_number = r.cr_order_number
 AND s.cs_item_sk = r.cr_item_sk

LEFT JOIN raw.date_dim ship
  ON ship.d_date_sk = s.cs_ship_date_sk

LEFT JOIN raw.date_dim ret
  ON ret.d_date_sk = r.cr_returned_date_sk;


/* ============================================================
   4. WEB RETURNS
   ============================================================ */

CREATE OR REPLACE TEMP TABLE check_web_returns AS
SELECT
    COUNT(*) AS total_rows,

    COUNT(*) FILTER (
        WHERE r.wr_returned_date_sk IS NULL
    ) AS return_date_null,

    COUNT(*) FILTER (
        WHERE r.wr_return_quantity IS NULL
    ) AS return_quantity_null,

    COUNT(*) FILTER (
        WHERE r.wr_return_warehouse_sk IS NULL
    ) AS return_warehouse_null,

    COUNT(*) FILTER (
        WHERE r.wr_return_quantity NOT BETWEEN 1 AND 100
    ) AS return_quantity_out_of_range,

    COUNT(*) FILTER (
        WHERE r.wr_return_warehouse_sk NOT BETWEEN 1 AND 15
    ) AS return_warehouse_out_of_range,

    COUNT(*) FILTER (
        WHERE s.ws_order_number IS NULL
    ) AS orphan_return,

    COUNT(*) FILTER (
        WHERE s.ws_order_number IS NOT NULL
          AND r.wr_return_quantity > s.ws_quantity
    ) AS return_gt_sale,

    COUNT(*) FILTER (
        WHERE r.wr_return_warehouse_sk
              <> s.ws_warehouse_sk
    ) AS business_policy_warehouse_mismatch,

    COUNT(*) FILTER (
        WHERE ret.d_date IS NULL
           OR ship.d_date IS NULL
    ) AS date_dim_missing,

    COUNT(*) FILTER (
        WHERE ret.d_date IS NOT NULL
          AND ship.d_date IS NOT NULL
          AND DATE_DIFF(
              'day',
              ship.d_date,
              ret.d_date
          ) NOT BETWEEN 2 AND 240
    ) AS return_lag_violation

FROM canonical_web_returns r

LEFT JOIN canonical_web_sales s
  ON s.ws_order_number = r.wr_order_number
 AND s.ws_item_sk = r.wr_item_sk

LEFT JOIN raw.date_dim ship
  ON ship.d_date_sk = s.ws_ship_date_sk

LEFT JOIN raw.date_dim ret
  ON ret.d_date_sk = r.wr_returned_date_sk;


/* ============================================================
   5. FINAL REPORT
   ============================================================ */

SELECT 'catalog_sales_sold_date_null' AS check_name,
       sold_date_null AS value
FROM check_catalog_sales

UNION ALL
SELECT 'catalog_sales_ship_date_null',
       ship_date_null
FROM check_catalog_sales

UNION ALL
SELECT 'catalog_sales_warehouse_null',
       warehouse_null
FROM check_catalog_sales

UNION ALL
SELECT 'catalog_sales_quantity_null',
       quantity_null
FROM check_catalog_sales

UNION ALL
SELECT 'catalog_sales_warehouse_out_of_range',
       warehouse_out_of_range
FROM check_catalog_sales

UNION ALL
SELECT 'catalog_sales_quantity_out_of_range',
       quantity_out_of_range
FROM check_catalog_sales

UNION ALL
SELECT 'catalog_sales_date_dim_missing',
       date_dim_missing
FROM check_catalog_sales

UNION ALL
SELECT 'catalog_sales_ship_lag_violation',
       ship_lag_violation
FROM check_catalog_sales


UNION ALL
SELECT 'web_sales_sold_date_null',
       sold_date_null
FROM check_web_sales

UNION ALL
SELECT 'web_sales_ship_date_null',
       ship_date_null
FROM check_web_sales

UNION ALL
SELECT 'web_sales_warehouse_null',
       warehouse_null
FROM check_web_sales

UNION ALL
SELECT 'web_sales_quantity_null',
       quantity_null
FROM check_web_sales

UNION ALL
SELECT 'web_sales_warehouse_out_of_range',
       warehouse_out_of_range
FROM check_web_sales

UNION ALL
SELECT 'web_sales_quantity_out_of_range',
       quantity_out_of_range
FROM check_web_sales

UNION ALL
SELECT 'web_sales_date_dim_missing',
       date_dim_missing
FROM check_web_sales

UNION ALL
SELECT 'web_sales_ship_lag_violation',
       ship_lag_violation
FROM check_web_sales


UNION ALL
SELECT 'catalog_returns_return_date_null',
       return_date_null
FROM check_catalog_returns

UNION ALL
SELECT 'catalog_returns_quantity_null',
       return_quantity_null
FROM check_catalog_returns

UNION ALL
SELECT 'catalog_returns_warehouse_null',
       return_warehouse_null
FROM check_catalog_returns

UNION ALL
SELECT 'catalog_returns_quantity_out_of_range',
       return_quantity_out_of_range
FROM check_catalog_returns

UNION ALL
SELECT 'catalog_returns_warehouse_out_of_range',
       return_warehouse_out_of_range
FROM check_catalog_returns

UNION ALL
SELECT 'catalog_returns_orphan',
       orphan_return
FROM check_catalog_returns

UNION ALL
SELECT 'catalog_returns_gt_sale',
       return_gt_sale
FROM check_catalog_returns

UNION ALL
SELECT 'catalog_returns_date_dim_missing',
       date_dim_missing
FROM check_catalog_returns

UNION ALL
SELECT 'catalog_returns_lag_violation',
       return_lag_violation
FROM check_catalog_returns


UNION ALL
SELECT 'web_returns_return_date_null',
       return_date_null
FROM check_web_returns

UNION ALL
SELECT 'web_returns_quantity_null',
       return_quantity_null
FROM check_web_returns

UNION ALL
SELECT 'web_returns_warehouse_null',
       return_warehouse_null
FROM check_web_returns

UNION ALL
SELECT 'web_returns_quantity_out_of_range',
       return_quantity_out_of_range
FROM check_web_returns

UNION ALL
SELECT 'web_returns_warehouse_out_of_range',
       return_warehouse_out_of_range
FROM check_web_returns

UNION ALL
SELECT 'web_returns_orphan',
       orphan_return
FROM check_web_returns

UNION ALL
SELECT 'web_returns_gt_sale',
       return_gt_sale
FROM check_web_returns

UNION ALL
SELECT 'web_returns_business_policy_warehouse_mismatch',
       business_policy_warehouse_mismatch
FROM check_web_returns

UNION ALL
SELECT 'web_returns_date_dim_missing',
       date_dim_missing
FROM check_web_returns

UNION ALL
SELECT 'web_returns_lag_violation',
       return_lag_violation
FROM check_web_returns

ORDER BY check_name;
