SET preserve_insertion_order = false;
SET memory_limit = '8GB';
SET temp_directory = 'D:/logistics-data/curated/tmp';

ATTACH 'D:/logistics-data/raw/tpcds-sf100.db' AS raw (READ_ONLY);


/* ============================================================
   1. SUPPLIERS
   ============================================================ */

DROP TABLE IF EXISTS suppliers;

CREATE TABLE suppliers AS
WITH manufacturer_ids AS (
    SELECT DISTINCT
        i_manufact_id
    FROM raw.item
    WHERE i_rec_end_date IS NULL
      AND i_manufact_id IS NOT NULL
)

SELECT
    CAST(i_manufact_id AS INTEGER) AS supplier_id,

    'SUPPLIER_'
    || LPAD(
        CAST(i_manufact_id AS VARCHAR),
        4,
        '0'
    ) AS supplier_code,

    'Supplier '
    || LPAD(
        CAST(i_manufact_id AS VARCHAR),
        4,
        '0'
    ) AS supplier_name,

    CAST(i_manufact_id AS INTEGER)
        AS source_manufacturer_id,

    'MANUFACTURER_ID'
        AS supplier_assignment_basis,

    'BUSINESS_POLICY'
        AS provenance

FROM manufacturer_ids

UNION ALL

SELECT
    1001,
    'SUPPLIER_UNKNOWN',
    'Unknown Supplier',
    NULL,
    'NULL_MANUFACTURER_FALLBACK',
    'BUSINESS_POLICY';


/* ============================================================
   2. PRODUCT -> SUPPLIER
   ============================================================ */

DROP TABLE IF EXISTS product_suppliers;

CREATE TABLE product_suppliers AS
SELECT
    i.i_item_sk,
    i.i_item_id,

    CAST(
        COALESCE(
            i.i_manufact_id,
            1001
        )
        AS INTEGER
    ) AS supplier_id,

    CASE
        WHEN i.i_manufact_id IS NOT NULL
            THEN 'MANUFACTURER_ID'
        ELSE 'NULL_MANUFACTURER_FALLBACK'
    END AS supplier_assignment_basis,

    'BUSINESS_POLICY'
        AS provenance

FROM raw.item i

WHERE i.i_rec_end_date IS NULL;


/* ============================================================
   3. PROCUREMENT COST BASIS
   ============================================================ */

DROP TABLE IF EXISTS procurement_cost_basis;

CREATE TABLE procurement_cost_basis AS
WITH current_item AS (
    SELECT
        i_item_sk,
        i_item_id,
        i_wholesale_cost

    FROM raw.item

    WHERE i_rec_end_date IS NULL
),

missing_cost AS (
    SELECT
        i_item_id
    FROM current_item
    WHERE i_wholesale_cost IS NULL
),

observed_cost AS (
    SELECT
        i.i_item_id,
        cs.cs_wholesale_cost AS wholesale_cost

    FROM raw.catalog_sales cs

    JOIN raw.item i
      ON i.i_item_sk = cs.cs_item_sk

    JOIN missing_cost m
      ON m.i_item_id = i.i_item_id

    WHERE cs.cs_wholesale_cost IS NOT NULL
      AND cs.cs_wholesale_cost > 0


    UNION ALL


    SELECT
        i.i_item_id,
        ws.ws_wholesale_cost

    FROM raw.web_sales ws

    JOIN raw.item i
      ON i.i_item_sk = ws.ws_item_sk

    JOIN missing_cost m
      ON m.i_item_id = i.i_item_id

    WHERE ws.ws_wholesale_cost IS NOT NULL
      AND ws.ws_wholesale_cost > 0
),

observed_median AS (
    SELECT
        i_item_id,

        MEDIAN(wholesale_cost)
            AS observed_transaction_median,

        COUNT(*)
            AS observation_count

    FROM observed_cost

    GROUP BY i_item_id
)

SELECT
    c.i_item_sk,
    c.i_item_id,

    CAST(
        COALESCE(
            c.i_wholesale_cost,
            o.observed_transaction_median
        )
        AS DECIMAL(18,2)
    ) AS procurement_unit_cost,

    CASE
        WHEN c.i_wholesale_cost IS NOT NULL
            THEN 'ITEM_WHOLESALE_COST'
        ELSE 'OBSERVED_TRANSACTION_MEDIAN'
    END AS cost_basis_source,

    CASE
        WHEN c.i_wholesale_cost IS NOT NULL
            THEN NULL
        ELSE o.observation_count
    END AS fallback_observation_count,

    'BUSINESS_POLICY'
        AS provenance

FROM current_item c

LEFT JOIN observed_median o
  ON o.i_item_id = c.i_item_id;

CHECKPOINT;


/* ============================================================
   VALIDATION
   ============================================================ */

WITH supplier_checks AS (
    SELECT
        COUNT(*) AS total_suppliers,

        COUNT(*) FILTER (
            WHERE supplier_assignment_basis
                = 'MANUFACTURER_ID'
        ) AS manufacturer_suppliers,

        COUNT(*) FILTER (
            WHERE supplier_assignment_basis
                = 'NULL_MANUFACTURER_FALLBACK'
        ) AS fallback_suppliers,

        COUNT(DISTINCT supplier_id)
            AS distinct_supplier_ids

    FROM suppliers
),

product_checks AS (
    SELECT
        COUNT(*) AS total_products,

        COUNT(DISTINCT i_item_id)
            AS distinct_products,

        COUNT(*) FILTER (
            WHERE supplier_id IS NULL
        ) AS supplier_null,

        COUNT(*) FILTER (
            WHERE supplier_id = 1001
        ) AS unknown_supplier_products,

        COUNT(*) FILTER (
            WHERE supplier_id NOT BETWEEN 1 AND 1001
        ) AS supplier_out_of_range

    FROM product_suppliers
),

cost_checks AS (
    SELECT
        COUNT(*) AS total_cost_rows,

        COUNT(DISTINCT i_item_id)
            AS distinct_cost_products,

        COUNT(*) FILTER (
            WHERE procurement_unit_cost IS NULL
        ) AS cost_null,

        COUNT(*) FILTER (
            WHERE procurement_unit_cost <= 0
        ) AS cost_nonpositive,

        COUNT(*) FILTER (
            WHERE cost_basis_source
                = 'ITEM_WHOLESALE_COST'
        ) AS item_wholesale_cost_rows,

        COUNT(*) FILTER (
            WHERE cost_basis_source
                = 'OBSERVED_TRANSACTION_MEDIAN'
        ) AS observed_median_rows,

        MIN(fallback_observation_count) FILTER (
            WHERE cost_basis_source
                = 'OBSERVED_TRANSACTION_MEDIAN'
        ) AS fallback_min_observations,

        MAX(fallback_observation_count) FILTER (
            WHERE cost_basis_source
                = 'OBSERVED_TRANSACTION_MEDIAN'
        ) AS fallback_max_observations

    FROM procurement_cost_basis
),

orphan_checks AS (
    SELECT
        COUNT(*) AS product_supplier_orphans

    FROM product_suppliers ps

    LEFT JOIN suppliers s
      ON s.supplier_id = ps.supplier_id

    WHERE s.supplier_id IS NULL
)

SELECT 'total_suppliers' AS check_name,
       total_suppliers AS value
FROM supplier_checks

UNION ALL
SELECT 'manufacturer_suppliers',
       manufacturer_suppliers
FROM supplier_checks

UNION ALL
SELECT 'fallback_suppliers',
       fallback_suppliers
FROM supplier_checks

UNION ALL
SELECT 'distinct_supplier_ids',
       distinct_supplier_ids
FROM supplier_checks

UNION ALL
SELECT 'total_products',
       total_products
FROM product_checks

UNION ALL
SELECT 'distinct_products',
       distinct_products
FROM product_checks

UNION ALL
SELECT 'supplier_null',
       supplier_null
FROM product_checks

UNION ALL
SELECT 'unknown_supplier_products',
       unknown_supplier_products
FROM product_checks

UNION ALL
SELECT 'supplier_out_of_range',
       supplier_out_of_range
FROM product_checks

UNION ALL
SELECT 'product_supplier_orphans',
       product_supplier_orphans
FROM orphan_checks

UNION ALL
SELECT 'total_cost_rows',
       total_cost_rows
FROM cost_checks

UNION ALL
SELECT 'distinct_cost_products',
       distinct_cost_products
FROM cost_checks

UNION ALL
SELECT 'cost_null',
       cost_null
FROM cost_checks

UNION ALL
SELECT 'cost_nonpositive',
       cost_nonpositive
FROM cost_checks

UNION ALL
SELECT 'item_wholesale_cost_rows',
       item_wholesale_cost_rows
FROM cost_checks

UNION ALL
SELECT 'observed_median_rows',
       observed_median_rows
FROM cost_checks

UNION ALL
SELECT 'fallback_min_observations',
       fallback_min_observations
FROM cost_checks

UNION ALL
SELECT 'fallback_max_observations',
       fallback_max_observations
FROM cost_checks;
