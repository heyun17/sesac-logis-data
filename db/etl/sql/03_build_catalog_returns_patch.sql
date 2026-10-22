SET preserve_insertion_order = false;
SET memory_limit = '8GB';
SET temp_directory = 'D:/logistics-data/curated/tmp';

ATTACH 'D:/logistics-data/raw/tpcds-sf100.db' AS raw (READ_ONLY);

CREATE OR REPLACE MACRO stable_u60(k) AS (
    CAST(
        '0x' || substr(
            sha256(CAST(k AS VARCHAR)),
            1,
            15
        )
        AS UBIGINT
    )
);

CREATE OR REPLACE MACRO stable_between(k, lo, hi) AS (
    CASE
        WHEN hi < lo THEN NULL
        ELSE lo + (stable_u60(k) % (hi - lo + 1))
    END
);

DROP TABLE IF EXISTS catalog_returns_patch;

CREATE TABLE catalog_returns_patch AS
WITH base AS (
    SELECT
        cr.cr_order_number,
        cr.cr_item_sk,

        cr.cr_returned_date_sk,

        cr.cr_return_quantity AS return_quantity_original,
        cr.cr_warehouse_sk AS return_warehouse_sk_original,
        cr.cr_reason_sk,

        cr.cr_return_amount,
        cr.cr_return_amt_inc_tax,
        cr.cr_return_tax,
        cr.cr_refunded_cash,
        cr.cr_reversed_charge,
        cr.cr_store_credit,

        cs.cs_sales_price,

        COALESCE(
            cs.cs_quantity,
            sp.quantity
        ) AS effective_sale_quantity,

        CASE
            WHEN cs.cs_quantity IS NOT NULL
                THEN 'ORIGINAL'
            ELSE sp.quantity_source
        END AS sale_quantity_source

    FROM raw.catalog_returns cr

    JOIN raw.catalog_sales cs
      ON cs.cs_order_number = cr.cr_order_number
     AND cs.cs_item_sk = cr.cr_item_sk

    LEFT JOIN catalog_outbound_patch sp
      ON sp.cs_order_number = cr.cr_order_number
     AND sp.cs_item_sk = cr.cr_item_sk

    WHERE cr.cr_return_quantity IS NULL
       OR cr.cr_warehouse_sk IS NULL
),

candidates AS (
    SELECT
        *,

        CASE
            WHEN cr_return_amount IS NOT NULL
             AND cs_sales_price IS NOT NULL
             AND cs_sales_price <> 0
            THEN CAST(
                ROUND(
                    cr_return_amount / cs_sales_price
                )
                AS INTEGER
            )
        END AS qa,

        CASE
            WHEN cr_return_amt_inc_tax IS NOT NULL
             AND cr_return_tax IS NOT NULL
             AND cs_sales_price IS NOT NULL
             AND cs_sales_price <> 0
            THEN CAST(
                ROUND(
                    (
                        cr_return_amt_inc_tax
                        - cr_return_tax
                    ) / cs_sales_price
                )
                AS INTEGER
            )
        END AS qb,

        CASE
            WHEN cr_refunded_cash IS NOT NULL
             AND cr_reversed_charge IS NOT NULL
             AND cr_store_credit IS NOT NULL
             AND cs_sales_price IS NOT NULL
             AND cs_sales_price <> 0
            THEN CAST(
                ROUND(
                    (
                        cr_refunded_cash
                        + cr_reversed_charge
                        + cr_store_credit
                    ) / cs_sales_price
                )
                AS INTEGER
            )
        END AS qc

    FROM base
),

validated AS (
    SELECT
        *,

        CASE
            WHEN qa BETWEEN 1 AND 100
             AND cs_sales_price * qa
                 = cr_return_amount
            THEN qa
        END AS va,

        CASE
            WHEN qb BETWEEN 1 AND 100
             AND cs_sales_price * qb
                 = cr_return_amt_inc_tax - cr_return_tax
            THEN qb
        END AS vb,

        CASE
            WHEN qc BETWEEN 1 AND 100
             AND cs_sales_price * qc
                 = cr_refunded_cash
                   + cr_reversed_charge
                   + cr_store_credit
            THEN qc
        END AS vc

    FROM candidates
),

resolved AS (
    SELECT
        *,
        COALESCE(
            va,
            vb,
            vc
        ) AS recovered_return_quantity

    FROM validated
)

SELECT
    cr_order_number,
    cr_item_sk,

    cr_returned_date_sk AS return_date_sk,

    return_quantity_original,

    CAST(
        CASE
            WHEN return_quantity_original IS NOT NULL
                THEN return_quantity_original

            WHEN recovered_return_quantity IS NOT NULL
                THEN recovered_return_quantity

            ELSE stable_between(
                'catalog|'
                || cr_order_number
                || '|'
                || cr_item_sk
                || '|return_quantity|v1',
                1,
                effective_sale_quantity
            )
        END
        AS INTEGER
    ) AS return_quantity,

    CASE
        WHEN return_quantity_original IS NOT NULL
            THEN 'ORIGINAL'

        WHEN recovered_return_quantity IS NOT NULL
            THEN 'EXACT_RECOVERY'

        ELSE 'DETERMINISTIC_ENRICHMENT'
    END AS return_quantity_source,

    return_warehouse_sk_original,

    CAST(
        COALESCE(
            return_warehouse_sk_original,

            stable_between(
                'catalog|'
                || cr_order_number
                || '|'
                || cr_item_sk
                || '|return_warehouse|v1',
                1,
                15
            )
        )
        AS INTEGER
    ) AS return_warehouse_sk,

    CASE
        WHEN return_warehouse_sk_original IS NOT NULL
            THEN 'ORIGINAL'
        ELSE 'DETERMINISTIC_ENRICHMENT'
    END AS return_warehouse_source,

    cr_reason_sk,

    effective_sale_quantity,
    sale_quantity_source

FROM resolved;

CHECKPOINT;


/* ============================================================
   CATALOG RETURNS PATCH VALIDATION
   ============================================================ */

WITH raw_stats AS (
    SELECT
        COUNT(*) AS raw_total_rows,

        COUNT(*) FILTER (
            WHERE cr_return_quantity IS NULL
               OR cr_warehouse_sk IS NULL
        ) AS expected_patch_rows

    FROM raw.catalog_returns
),

patch_stats AS (
    SELECT
        COUNT(*) AS patch_rows,

        COUNT(*) FILTER (
            WHERE return_quantity IS NULL
        ) AS return_quantity_still_null,

        COUNT(*) FILTER (
            WHERE return_quantity NOT BETWEEN 1 AND 100
        ) AS return_quantity_out_of_range,

        COUNT(*) FILTER (
            WHERE return_quantity_original IS NOT NULL
              AND return_quantity <> return_quantity_original
        ) AS return_quantity_original_changed,

        COUNT(*) FILTER (
            WHERE return_quantity > effective_sale_quantity
        ) AS return_gt_sale,

        COUNT(*) FILTER (
            WHERE return_warehouse_sk IS NULL
        ) AS warehouse_still_null,

        COUNT(*) FILTER (
            WHERE return_warehouse_sk NOT BETWEEN 1 AND 15
        ) AS warehouse_out_of_range,

        COUNT(*) FILTER (
            WHERE return_warehouse_sk_original IS NOT NULL
              AND return_warehouse_sk
                  <> return_warehouse_sk_original
        ) AS warehouse_original_changed,

        COUNT(*) FILTER (
            WHERE return_quantity_source = 'EXACT_RECOVERY'
        ) AS quantity_exact_recovery,

        COUNT(*) FILTER (
            WHERE return_quantity_source
                = 'DETERMINISTIC_ENRICHMENT'
        ) AS quantity_enriched,

        COUNT(*) FILTER (
            WHERE return_warehouse_source
                = 'DETERMINISTIC_ENRICHMENT'
        ) AS warehouse_enriched

    FROM catalog_returns_patch
),

duplicate_stats AS (
    SELECT
        COALESCE(
            SUM(row_count - 1),
            0
        ) AS duplicate_key_rows

    FROM (
        SELECT
            cr_order_number,
            cr_item_sk,
            COUNT(*) AS row_count

        FROM catalog_returns_patch

        GROUP BY
            cr_order_number,
            cr_item_sk

        HAVING COUNT(*) > 1
    )
)

SELECT 'raw_total_rows' AS check_name,
       raw_total_rows AS value
FROM raw_stats

UNION ALL
SELECT 'expected_patch_rows',
       expected_patch_rows
FROM raw_stats

UNION ALL
SELECT 'patch_rows',
       patch_rows
FROM patch_stats

UNION ALL
SELECT 'duplicate_key_rows',
       duplicate_key_rows
FROM duplicate_stats

UNION ALL
SELECT 'return_quantity_still_null',
       return_quantity_still_null
FROM patch_stats

UNION ALL
SELECT 'return_quantity_out_of_range',
       return_quantity_out_of_range
FROM patch_stats

UNION ALL
SELECT 'return_quantity_original_changed',
       return_quantity_original_changed
FROM patch_stats

UNION ALL
SELECT 'return_gt_sale',
       return_gt_sale
FROM patch_stats

UNION ALL
SELECT 'warehouse_still_null',
       warehouse_still_null
FROM patch_stats

UNION ALL
SELECT 'warehouse_out_of_range',
       warehouse_out_of_range
FROM patch_stats

UNION ALL
SELECT 'warehouse_original_changed',
       warehouse_original_changed
FROM patch_stats

UNION ALL
SELECT 'quantity_exact_recovery',
       quantity_exact_recovery
FROM patch_stats

UNION ALL
SELECT 'quantity_enriched',
       quantity_enriched
FROM patch_stats

UNION ALL
SELECT 'warehouse_enriched',
       warehouse_enriched
FROM patch_stats;
