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

DROP TABLE IF EXISTS web_returns_patch;

CREATE TABLE web_returns_patch AS
WITH base AS (
    SELECT
        wr.wr_order_number,
        wr.wr_item_sk,

        wr.wr_returned_date_sk
            AS return_date_sk_original,

        wr.wr_return_quantity
            AS return_quantity_original,

        wr.wr_reason_sk,

        wr.wr_return_amt,
        wr.wr_return_amt_inc_tax,
        wr.wr_return_tax,
        wr.wr_refunded_cash,
        wr.wr_reversed_charge,
        wr.wr_account_credit,

        ws.ws_sales_price,

        COALESCE(
            ws.ws_quantity,
            sp.quantity
        ) AS effective_sale_quantity,

        CASE
            WHEN ws.ws_quantity IS NOT NULL
                THEN 'ORIGINAL'
            ELSE sp.quantity_source
        END AS sale_quantity_source,

        COALESCE(
            ws.ws_ship_date_sk,
            sp.ship_date_sk
        ) AS effective_ship_date_sk,

        CASE
            WHEN ws.ws_ship_date_sk IS NOT NULL
                THEN 'ORIGINAL'
            ELSE sp.ship_date_source
        END AS ship_date_source,

        COALESCE(
            ws.ws_warehouse_sk,
            sp.warehouse_sk
        ) AS effective_outbound_warehouse_sk,

        CASE
            WHEN ws.ws_warehouse_sk IS NOT NULL
                THEN 'ORIGINAL'
            ELSE sp.warehouse_source
        END AS outbound_warehouse_source

    FROM raw.web_returns wr

    JOIN raw.web_sales ws
      ON ws.ws_order_number = wr.wr_order_number
     AND ws.ws_item_sk = wr.wr_item_sk

    LEFT JOIN web_outbound_patch sp
      ON sp.ws_order_number = wr.wr_order_number
     AND sp.ws_item_sk = wr.wr_item_sk

    WHERE wr.wr_returned_date_sk IS NULL
       OR wr.wr_return_quantity IS NULL
),

candidates AS (
    SELECT
        *,

        CASE
            WHEN wr_return_amt IS NOT NULL
             AND ws_sales_price IS NOT NULL
             AND ws_sales_price <> 0
            THEN CAST(
                ROUND(
                    wr_return_amt / ws_sales_price
                )
                AS INTEGER
            )
        END AS qa,

        CASE
            WHEN wr_return_amt_inc_tax IS NOT NULL
             AND wr_return_tax IS NOT NULL
             AND ws_sales_price IS NOT NULL
             AND ws_sales_price <> 0
            THEN CAST(
                ROUND(
                    (
                        wr_return_amt_inc_tax
                        - wr_return_tax
                    ) / ws_sales_price
                )
                AS INTEGER
            )
        END AS qb,

        CASE
            WHEN wr_refunded_cash IS NOT NULL
             AND wr_reversed_charge IS NOT NULL
             AND wr_account_credit IS NOT NULL
             AND ws_sales_price IS NOT NULL
             AND ws_sales_price <> 0
            THEN CAST(
                ROUND(
                    (
                        wr_refunded_cash
                        + wr_reversed_charge
                        + wr_account_credit
                    ) / ws_sales_price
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
             AND ws_sales_price * qa
                 = wr_return_amt
            THEN qa
        END AS va,

        CASE
            WHEN qb BETWEEN 1 AND 100
             AND ws_sales_price * qb
                 = wr_return_amt_inc_tax
                   - wr_return_tax
            THEN qb
        END AS vb,

        CASE
            WHEN qc BETWEEN 1 AND 100
             AND ws_sales_price * qc
                 = wr_refunded_cash
                   + wr_reversed_charge
                   + wr_account_credit
            THEN qc
        END AS vc

    FROM candidates
),

quantity_resolved AS (
    SELECT
        *,

        COALESCE(
            va,
            vb,
            vc
        ) AS recovered_return_quantity

    FROM validated
),

quantity_final AS (
    SELECT
        *,

        CAST(
            CASE
                WHEN return_quantity_original IS NOT NULL
                    THEN return_quantity_original

                WHEN recovered_return_quantity IS NOT NULL
                    THEN recovered_return_quantity

                ELSE stable_between(
                    'web|'
                    || wr_order_number
                    || '|'
                    || wr_item_sk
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
        END AS return_quantity_source

    FROM quantity_resolved
),

dated AS (
    SELECT
        q.*,

        ship.d_date AS effective_ship_date,
        original_return.d_date AS original_return_date

    FROM quantity_final q

    LEFT JOIN raw.date_dim ship
      ON ship.d_date_sk = q.effective_ship_date_sk

    LEFT JOIN raw.date_dim original_return
      ON original_return.d_date_sk
       = q.return_date_sk_original
),

date_resolved AS (
    SELECT
        *,

        CASE
            WHEN return_date_sk_original IS NOT NULL
                THEN original_return_date

            ELSE effective_ship_date
                 + CAST(
                     stable_between(
                         'web|'
                         || wr_order_number
                         || '|'
                         || wr_item_sk
                         || '|return_date|v1',

                         2,
                         240
                     )
                     AS INTEGER
                 )
        END AS return_date

    FROM dated
),

date_final AS (
    SELECT
        d.*,

        CAST(
            COALESCE(
                d.return_date_sk_original,
                generated.d_date_sk
            )
            AS INTEGER
        ) AS return_date_sk,

        CASE
            WHEN d.return_date_sk_original IS NOT NULL
                THEN 'ORIGINAL'
            ELSE 'DETERMINISTIC_ENRICHMENT'
        END AS return_date_source

    FROM date_resolved d

    LEFT JOIN raw.date_dim generated
      ON generated.d_date = d.return_date
)

SELECT
    wr_order_number,
    wr_item_sk,

    return_date_sk_original,
    return_date_sk,
    return_date,
    return_date_source,

    return_quantity_original,
    return_quantity,
    return_quantity_source,

    CAST(
        effective_outbound_warehouse_sk
        AS INTEGER
    ) AS return_warehouse_sk,

    'BUSINESS_POLICY'
        AS return_warehouse_source,

    wr_reason_sk,

    effective_sale_quantity,
    sale_quantity_source,

    effective_ship_date_sk,
    effective_ship_date,
    ship_date_source,

    effective_outbound_warehouse_sk,
    outbound_warehouse_source

FROM date_final;

CHECKPOINT;


/* ============================================================
   WEB RETURNS PATCH VALIDATION
   ============================================================ */

WITH raw_stats AS (
    SELECT
        COUNT(*) AS raw_total_rows,

        COUNT(*) FILTER (
            WHERE wr_returned_date_sk IS NULL
               OR wr_return_quantity IS NULL
        ) AS expected_patch_rows

    FROM raw.web_returns
),

patch_stats AS (
    SELECT
        COUNT(*) AS patch_rows,

        COUNT(*) FILTER (
            WHERE return_date_sk IS NULL
               OR return_date IS NULL
        ) AS return_date_still_null,

        COUNT(*) FILTER (
            WHERE return_date_sk_original IS NOT NULL
              AND return_date_sk
                  <> return_date_sk_original
        ) AS return_date_original_changed,

        COUNT(*) FILTER (
            WHERE DATE_DIFF(
                'day',
                effective_ship_date,
                return_date
            ) NOT BETWEEN 2 AND 240
        ) AS return_lag_out_of_range,

        COUNT(*) FILTER (
            WHERE return_quantity IS NULL
        ) AS return_quantity_still_null,

        COUNT(*) FILTER (
            WHERE return_quantity NOT BETWEEN 1 AND 100
        ) AS return_quantity_out_of_range,

        COUNT(*) FILTER (
            WHERE return_quantity_original IS NOT NULL
              AND return_quantity
                  <> return_quantity_original
        ) AS return_quantity_original_changed,

        COUNT(*) FILTER (
            WHERE return_quantity
                > effective_sale_quantity
        ) AS return_gt_sale,

        COUNT(*) FILTER (
            WHERE return_warehouse_sk IS NULL
        ) AS warehouse_still_null,

        COUNT(*) FILTER (
            WHERE return_warehouse_sk
                NOT BETWEEN 1 AND 15
        ) AS warehouse_out_of_range,

        COUNT(*) FILTER (
            WHERE return_date_source
                = 'DETERMINISTIC_ENRICHMENT'
        ) AS return_date_enriched,

        COUNT(*) FILTER (
            WHERE return_quantity_source
                = 'EXACT_RECOVERY'
        ) AS quantity_exact_recovery,

        COUNT(*) FILTER (
            WHERE return_quantity_source
                = 'DETERMINISTIC_ENRICHMENT'
        ) AS quantity_enriched,

        COUNT(*) FILTER (
            WHERE return_warehouse_source
                = 'BUSINESS_POLICY'
        ) AS warehouse_business_policy

    FROM web_returns_patch
),

duplicate_stats AS (
    SELECT
        COALESCE(
            SUM(row_count - 1),
            0
        ) AS duplicate_key_rows

    FROM (
        SELECT
            wr_order_number,
            wr_item_sk,
            COUNT(*) AS row_count

        FROM web_returns_patch

        GROUP BY
            wr_order_number,
            wr_item_sk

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

SELECT 'return_date_still_null',
       return_date_still_null
FROM patch_stats

UNION ALL

SELECT 'return_date_original_changed',
       return_date_original_changed
FROM patch_stats

UNION ALL

SELECT 'return_lag_out_of_range',
       return_lag_out_of_range
FROM patch_stats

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

SELECT 'return_date_enriched',
       return_date_enriched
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

SELECT 'warehouse_business_policy',
       warehouse_business_policy
FROM patch_stats;
