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

DROP TABLE IF EXISTS catalog_outbound_patch;

CREATE TABLE catalog_outbound_patch AS
WITH target AS (
    SELECT
        cs_order_number,
        cs_item_sk,

        cs_bill_customer_sk,
        cs_ship_customer_sk,
        cs_ship_mode_sk,
        cs_call_center_sk,
        cs_catalog_page_sk,
        cs_promo_sk,

        cs_sold_date_sk AS sold_date_sk_original,
        cs_ship_date_sk AS ship_date_sk_original,
        cs_warehouse_sk AS warehouse_sk_original,
        cs_quantity AS quantity_original,

        cs_sales_price,
        cs_wholesale_cost,
        cs_list_price,

        cs_ext_sales_price,
        cs_ext_wholesale_cost,
        cs_ext_list_price,
        cs_ext_discount_amt,

        cs_coupon_amt,
        cs_net_paid,
        cs_net_paid_inc_ship,
        cs_net_paid_inc_tax,
        cs_net_paid_inc_ship_tax,
        cs_ext_ship_cost,
        cs_ext_tax,
        cs_net_profit

    FROM raw.catalog_sales

    WHERE cs_sold_date_sk IS NULL
       OR cs_ship_date_sk IS NULL
       OR cs_warehouse_sk IS NULL
       OR cs_quantity IS NULL
),

target_orders AS (
    SELECT DISTINCT
        cs_order_number
    FROM target
    WHERE sold_date_sk_original IS NULL
),

order_dates AS (
    SELECT
        s.cs_order_number,
        MAX(s.cs_sold_date_sk) AS recovered_sold_date_sk

    FROM raw.catalog_sales s

    JOIN target_orders t
      ON t.cs_order_number = s.cs_order_number

    WHERE s.cs_sold_date_sk IS NOT NULL

    GROUP BY s.cs_order_number
),

base AS (
    SELECT
        t.*,

        od.recovered_sold_date_sk,

        cr.cr_returned_date_sk,
        cr.cr_return_quantity

    FROM target t

    LEFT JOIN order_dates od
      ON od.cs_order_number = t.cs_order_number

    LEFT JOIN raw.catalog_returns cr
      ON cr.cr_order_number = t.cs_order_number
     AND cr.cr_item_sk = t.cs_item_sk
),

s0 AS (
    SELECT
        *,

        COALESCE(
            sold_date_sk_original,
            recovered_sold_date_sk
        ) AS sold_date_sk,

        CASE
            WHEN sold_date_sk_original IS NOT NULL
                THEN 'ORIGINAL'
            ELSE 'EXACT_RECOVERY'
        END AS sold_date_source,

        CAST(
            COALESCE(
                warehouse_sk_original,

                stable_between(
                    'catalog|'
                    || cs_order_number
                    || '|'
                    || cs_item_sk
                    || '|warehouse|v1',
                    1,
                    15
                )
            )
            AS INTEGER
        ) AS warehouse_sk,

        CASE
            WHEN warehouse_sk_original IS NOT NULL
                THEN 'ORIGINAL'
            ELSE 'DETERMINISTIC_ENRICHMENT'
        END AS warehouse_source,

        cs_net_paid AS np0,

        CASE
            WHEN cs_ext_sales_price IS NOT NULL
             AND cs_coupon_amt IS NOT NULL
            THEN cs_ext_sales_price - cs_coupon_amt
        END AS np1,

        CASE
            WHEN cs_ext_list_price IS NOT NULL
             AND cs_ext_discount_amt IS NOT NULL
             AND cs_coupon_amt IS NOT NULL
            THEN cs_ext_list_price
                 - cs_ext_discount_amt
                 - cs_coupon_amt
        END AS np2,

        CASE
            WHEN cs_net_paid_inc_ship IS NOT NULL
             AND cs_ext_ship_cost IS NOT NULL
            THEN cs_net_paid_inc_ship
                 - cs_ext_ship_cost
        END AS np3,

        CASE
            WHEN cs_net_paid_inc_tax IS NOT NULL
             AND cs_ext_tax IS NOT NULL
            THEN cs_net_paid_inc_tax
                 - cs_ext_tax
        END AS np4,

        CASE
            WHEN cs_net_paid_inc_ship_tax IS NOT NULL
             AND cs_ext_ship_cost IS NOT NULL
             AND cs_ext_tax IS NOT NULL
            THEN cs_net_paid_inc_ship_tax
                 - cs_ext_ship_cost
                 - cs_ext_tax
        END AS np5,

        CASE
            WHEN cs_net_paid_inc_ship IS NOT NULL
             AND cs_net_paid_inc_tax IS NOT NULL
             AND cs_net_paid_inc_ship_tax IS NOT NULL
            THEN cs_net_paid_inc_ship
                 + cs_net_paid_inc_tax
                 - cs_net_paid_inc_ship_tax
        END AS np6,

        CASE
            WHEN cs_net_profit IS NOT NULL
             AND cs_ext_wholesale_cost IS NOT NULL
            THEN cs_net_profit
                 + cs_ext_wholesale_cost
        END AS np7

    FROM base
),

s1 AS (
    SELECT
        *,
        COALESCE(
            np0,
            np1,
            np2,
            np3,
            np4,
            np5,
            np6,
            np7
        ) AS np

    FROM s0
),

s2 AS (
    SELECT
        *,

        COALESCE(
            cs_ext_sales_price,

            CASE
                WHEN np IS NOT NULL
                 AND cs_coupon_amt IS NOT NULL
                THEN np + cs_coupon_amt
            END,

            CASE
                WHEN cs_ext_list_price IS NOT NULL
                 AND cs_ext_discount_amt IS NOT NULL
                THEN cs_ext_list_price
                     - cs_ext_discount_amt
            END
        ) AS es,

        COALESCE(
            cs_ext_wholesale_cost,

            CASE
                WHEN np IS NOT NULL
                 AND cs_net_profit IS NOT NULL
                THEN np - cs_net_profit
            END
        ) AS ew

    FROM s1
),

s3 AS (
    SELECT
        *,

        COALESCE(
            cs_ext_list_price,

            CASE
                WHEN es IS NOT NULL
                 AND cs_ext_discount_amt IS NOT NULL
                THEN es + cs_ext_discount_amt
            END
        ) AS el

    FROM s2
),

quantity_candidates AS (
    SELECT
        *,

        CASE
            WHEN es IS NOT NULL
             AND cs_sales_price IS NOT NULL
             AND cs_sales_price <> 0
            THEN CAST(
                ROUND(es / cs_sales_price)
                AS INTEGER
            )
        END AS qa,

        CASE
            WHEN ew IS NOT NULL
             AND cs_wholesale_cost IS NOT NULL
             AND cs_wholesale_cost <> 0
            THEN CAST(
                ROUND(ew / cs_wholesale_cost)
                AS INTEGER
            )
        END AS qb,

        CASE
            WHEN el IS NOT NULL
             AND cs_list_price IS NOT NULL
             AND cs_list_price <> 0
            THEN CAST(
                ROUND(el / cs_list_price)
                AS INTEGER
            )
        END AS qc,

        CASE
            WHEN cs_ext_discount_amt IS NOT NULL
             AND cs_list_price IS NOT NULL
             AND cs_sales_price IS NOT NULL
             AND cs_list_price <> cs_sales_price
            THEN CAST(
                ROUND(
                    cs_ext_discount_amt /
                    (cs_list_price - cs_sales_price)
                )
                AS INTEGER
            )
        END AS qd,

        CASE
            WHEN cs_net_profit IS NOT NULL
             AND cs_coupon_amt IS NOT NULL
             AND cs_sales_price IS NOT NULL
             AND cs_wholesale_cost IS NOT NULL
             AND cs_sales_price <> cs_wholesale_cost
            THEN CAST(
                ROUND(
                    (cs_net_profit + cs_coupon_amt) /
                    (cs_sales_price - cs_wholesale_cost)
                )
                AS INTEGER
            )
        END AS qe,

        CASE
            WHEN cs_net_profit IS NOT NULL
             AND cs_coupon_amt IS NOT NULL
             AND cs_ext_discount_amt IS NOT NULL
             AND cs_list_price IS NOT NULL
             AND cs_wholesale_cost IS NOT NULL
             AND cs_list_price <> cs_wholesale_cost
            THEN CAST(
                ROUND(
                    (
                        cs_net_profit
                        + cs_coupon_amt
                        + cs_ext_discount_amt
                    ) /
                    (
                        cs_list_price
                        - cs_wholesale_cost
                    )
                )
                AS INTEGER
            )
        END AS qf

    FROM s3
),

quantity_validated AS (
    SELECT
        *,

        CASE
            WHEN qa BETWEEN 1 AND 100
             AND cs_sales_price * qa = es
            THEN qa
        END AS va,

        CASE
            WHEN qb BETWEEN 1 AND 100
             AND cs_wholesale_cost * qb = ew
            THEN qb
        END AS vb,

        CASE
            WHEN qc BETWEEN 1 AND 100
             AND cs_list_price * qc = el
            THEN qc
        END AS vc,

        CASE
            WHEN qd BETWEEN 1 AND 100
             AND (
                    cs_list_price
                    - cs_sales_price
                 ) * qd
                 = cs_ext_discount_amt
            THEN qd
        END AS vd,

        CASE
            WHEN qe BETWEEN 1 AND 100
             AND (
                    cs_sales_price
                    - cs_wholesale_cost
                 ) * qe
                 = cs_net_profit
                   + cs_coupon_amt
            THEN qe
        END AS ve,

        CASE
            WHEN qf BETWEEN 1 AND 100
             AND (
                    cs_list_price
                    - cs_wholesale_cost
                 ) * qf
                 = cs_net_profit
                   + cs_coupon_amt
                   + cs_ext_discount_amt
            THEN qf
        END AS vf

    FROM quantity_candidates
),

quantity_resolved AS (
    SELECT
        *,

        COALESCE(
            va,
            vb,
            vc,
            vd,
            ve,
            vf
        ) AS recovered_quantity

    FROM quantity_validated
),

quantity_final AS (
    SELECT
        *,

        CAST(
            CASE
                WHEN quantity_original IS NOT NULL
                    THEN quantity_original

                WHEN recovered_quantity IS NOT NULL
                    THEN recovered_quantity

                ELSE stable_between(
                    'catalog|'
                    || cs_order_number
                    || '|'
                    || cs_item_sk
                    || '|sale_quantity|v1',

                    CASE
                        WHEN cr_return_quantity IS NOT NULL
                            THEN cr_return_quantity
                        ELSE 1
                    END,

                    100
                )
            END
            AS INTEGER
        ) AS quantity,

        CASE
            WHEN quantity_original IS NOT NULL
                THEN 'ORIGINAL'

            WHEN recovered_quantity IS NOT NULL
                THEN 'EXACT_RECOVERY'

            ELSE 'DETERMINISTIC_ENRICHMENT'
        END AS quantity_source

    FROM quantity_resolved
),

dated AS (
    SELECT
        q.*,

        sold.d_date AS sold_date,
        ret.d_date AS return_date,
        original_ship.d_date AS original_ship_date

    FROM quantity_final q

    LEFT JOIN raw.date_dim sold
      ON sold.d_date_sk = q.sold_date_sk

    LEFT JOIN raw.date_dim ret
      ON ret.d_date_sk = q.cr_returned_date_sk

    LEFT JOIN raw.date_dim original_ship
      ON original_ship.d_date_sk
       = q.ship_date_sk_original
),

ship_bounds AS (
    SELECT
        *,

        CASE
            WHEN return_date IS NULL
                THEN sold_date + 2

            ELSE GREATEST(
                sold_date + 2,
                return_date - 180
            )
        END AS ship_date_min,

        CASE
            WHEN return_date IS NULL
                THEN sold_date + 90

            ELSE LEAST(
                sold_date + 90,
                return_date - 4
            )
        END AS ship_date_max

    FROM dated
),

ship_resolved AS (
    SELECT
        *,

        CASE
            WHEN ship_date_sk_original IS NOT NULL
                THEN original_ship_date

            WHEN ship_date_min = ship_date_max
                THEN ship_date_min

            WHEN ship_date_min < ship_date_max
                THEN ship_date_min
                     + CAST(
                         stable_between(
                             'catalog|'
                             || cs_order_number
                             || '|'
                             || cs_item_sk
                             || '|ship_date|v1',

                             0,

                             DATE_DIFF(
                                 'day',
                                 ship_date_min,
                                 ship_date_max
                             )
                         )
                         AS INTEGER
                     )

            ELSE NULL
        END AS ship_date

    FROM ship_bounds
),

ship_final AS (
    SELECT
        s.*,

        CAST(
            COALESCE(
                s.ship_date_sk_original,
                generated.d_date_sk
            )
            AS INTEGER
        ) AS ship_date_sk,

        CASE
            WHEN s.ship_date_sk_original IS NOT NULL
                THEN 'ORIGINAL'

            WHEN s.ship_date_min = s.ship_date_max
                THEN 'EXACT_RECOVERY'

            ELSE 'DETERMINISTIC_ENRICHMENT'
        END AS ship_date_source

    FROM ship_resolved s

    LEFT JOIN raw.date_dim generated
      ON generated.d_date = s.ship_date
)

SELECT
    'catalog' AS channel,

    cs_order_number,
    cs_item_sk,

    cs_bill_customer_sk,
    cs_ship_customer_sk,
    cs_ship_mode_sk,
    cs_call_center_sk,
    cs_catalog_page_sk,
    cs_promo_sk,

    sold_date_sk_original,
    CAST(sold_date_sk AS INTEGER) AS sold_date_sk,
    sold_date,
    sold_date_source,

    warehouse_sk_original,
    warehouse_sk,
    warehouse_source,

    quantity_original,
    quantity,
    quantity_source,

    ship_date_sk_original,
    ship_date_sk,
    ship_date,
    ship_date_source,

    cr_returned_date_sk AS constraint_return_date_sk,
    return_date AS constraint_return_date,
    cr_return_quantity AS constraint_return_quantity,

    ship_date_min,
    ship_date_max,

    cs_sales_price,
    cs_ext_sales_price,
    cs_coupon_amt,
    cs_net_paid

FROM ship_final;

CHECKPOINT;


/* ============================================================
   FULL CATALOG PATCH VALIDATION
   ============================================================ */

WITH raw_stats AS (
    SELECT
        COUNT(*) AS raw_total_rows,

        COUNT(*) FILTER (
            WHERE cs_sold_date_sk IS NULL
               OR cs_ship_date_sk IS NULL
               OR cs_warehouse_sk IS NULL
               OR cs_quantity IS NULL
        ) AS expected_patch_rows

    FROM raw.catalog_sales
),

patch_stats AS (
    SELECT
        COUNT(*) AS patch_rows,

        COUNT(*) FILTER (
            WHERE sold_date_sk IS NULL
        ) AS sold_date_still_null,

        COUNT(*) FILTER (
            WHERE sold_date_sk_original IS NOT NULL
              AND sold_date_sk <> sold_date_sk_original
        ) AS sold_date_original_changed,

        COUNT(*) FILTER (
            WHERE warehouse_sk IS NULL
        ) AS warehouse_still_null,

        COUNT(*) FILTER (
            WHERE warehouse_sk NOT BETWEEN 1 AND 15
        ) AS warehouse_out_of_range,

        COUNT(*) FILTER (
            WHERE warehouse_sk_original IS NOT NULL
              AND warehouse_sk <> warehouse_sk_original
        ) AS warehouse_original_changed,

        COUNT(*) FILTER (
            WHERE quantity IS NULL
        ) AS quantity_still_null,

        COUNT(*) FILTER (
            WHERE quantity NOT BETWEEN 1 AND 100
        ) AS quantity_out_of_range,

        COUNT(*) FILTER (
            WHERE quantity_original IS NOT NULL
              AND quantity <> quantity_original
        ) AS quantity_original_changed,

        COUNT(*) FILTER (
            WHERE constraint_return_quantity IS NOT NULL
              AND constraint_return_quantity > quantity
        ) AS return_gt_sale,

        COUNT(*) FILTER (
            WHERE ship_date_sk IS NULL
               OR ship_date IS NULL
        ) AS ship_date_still_null,

        COUNT(*) FILTER (
            WHERE ship_date_sk_original IS NOT NULL
              AND ship_date_sk <> ship_date_sk_original
        ) AS ship_date_original_changed,

        COUNT(*) FILTER (
            WHERE DATE_DIFF(
                      'day',
                      sold_date,
                      ship_date
                  ) NOT BETWEEN 2 AND 90
        ) AS ship_lag_out_of_range,

        COUNT(*) FILTER (
            WHERE constraint_return_date IS NOT NULL
              AND DATE_DIFF(
                      'day',
                      ship_date,
                      constraint_return_date
                  ) NOT BETWEEN 4 AND 180
        ) AS return_lag_out_of_range,

        COUNT(*) FILTER (
            WHERE sold_date_source = 'EXACT_RECOVERY'
        ) AS sold_date_exact_recovery,

        COUNT(*) FILTER (
            WHERE warehouse_source
                = 'DETERMINISTIC_ENRICHMENT'
        ) AS warehouse_enriched,

        COUNT(*) FILTER (
            WHERE quantity_source = 'EXACT_RECOVERY'
        ) AS quantity_exact_recovery,

        COUNT(*) FILTER (
            WHERE quantity_source
                = 'DETERMINISTIC_ENRICHMENT'
        ) AS quantity_enriched,

        COUNT(*) FILTER (
            WHERE ship_date_source = 'EXACT_RECOVERY'
        ) AS ship_date_exact_recovery,

        COUNT(*) FILTER (
            WHERE ship_date_source
                = 'DETERMINISTIC_ENRICHMENT'
        ) AS ship_date_enriched

    FROM catalog_outbound_patch
),

duplicate_stats AS (
    SELECT
        COALESCE(
            SUM(row_count - 1),
            0
        ) AS duplicate_key_rows

    FROM (
        SELECT
            cs_order_number,
            cs_item_sk,
            COUNT(*) AS row_count

        FROM catalog_outbound_patch

        GROUP BY
            cs_order_number,
            cs_item_sk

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
SELECT 'sold_date_still_null',
       sold_date_still_null
FROM patch_stats

UNION ALL
SELECT 'sold_date_original_changed',
       sold_date_original_changed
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
SELECT 'quantity_still_null',
       quantity_still_null
FROM patch_stats

UNION ALL
SELECT 'quantity_out_of_range',
       quantity_out_of_range
FROM patch_stats

UNION ALL
SELECT 'quantity_original_changed',
       quantity_original_changed
FROM patch_stats

UNION ALL
SELECT 'return_gt_sale',
       return_gt_sale
FROM patch_stats

UNION ALL
SELECT 'ship_date_still_null',
       ship_date_still_null
FROM patch_stats

UNION ALL
SELECT 'ship_date_original_changed',
       ship_date_original_changed
FROM patch_stats

UNION ALL
SELECT 'ship_lag_out_of_range',
       ship_lag_out_of_range
FROM patch_stats

UNION ALL
SELECT 'return_lag_out_of_range',
       return_lag_out_of_range
FROM patch_stats

UNION ALL
SELECT 'sold_date_exact_recovery',
       sold_date_exact_recovery
FROM patch_stats

UNION ALL
SELECT 'warehouse_enriched',
       warehouse_enriched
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
SELECT 'ship_date_exact_recovery',
       ship_date_exact_recovery
FROM patch_stats

UNION ALL
SELECT 'ship_date_enriched',
       ship_date_enriched
FROM patch_stats;
