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


/* ============================================================
   1. NULL return_quantity 중 정확복구 가능한 값 계산
   ============================================================ */

CREATE OR REPLACE TEMP TABLE catalog_exact_return_quantity AS
WITH base AS (
    SELECT
        cr.cr_order_number,
        cr.cr_item_sk,

        cr.cr_return_amount,
        cr.cr_return_amt_inc_tax,
        cr.cr_return_tax,
        cr.cr_refunded_cash,
        cr.cr_reversed_charge,
        cr.cr_store_credit,

        cs.cs_sales_price

    FROM raw.catalog_returns cr

    JOIN raw.catalog_sales cs
      ON cs.cs_order_number = cr.cr_order_number
     AND cs.cs_item_sk = cr.cr_item_sk

    WHERE cr.cr_return_quantity IS NULL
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
             AND cs_sales_price * qa = cr_return_amount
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
)

SELECT
    cr_order_number,
    cr_item_sk,
    COALESCE(va, vb, vc) AS recovered_return_quantity

FROM validated

WHERE COALESCE(va, vb, vc) IS NOT NULL;


/* ============================================================
   2. 판매수량 deterministic enrichment 재계산 대상 보관
   ============================================================ */

CREATE OR REPLACE TEMP TABLE catalog_sale_quantity_reconcile AS
SELECT
    p.cs_order_number,
    p.cs_item_sk,

    p.quantity AS old_sale_quantity,

    e.recovered_return_quantity,

    CAST(
        stable_between(
            'catalog|'
            || p.cs_order_number
            || '|'
            || p.cs_item_sk
            || '|sale_quantity|v1',

            e.recovered_return_quantity,
            100
        )
        AS INTEGER
    ) AS new_sale_quantity

FROM catalog_outbound_patch p

JOIN catalog_exact_return_quantity e
  ON e.cr_order_number = p.cs_order_number
 AND e.cr_item_sk = p.cs_item_sk

WHERE p.quantity_source = 'DETERMINISTIC_ENRICHMENT';


/* ============================================================
   3. 판매 patch 수정
   ============================================================ */

UPDATE catalog_outbound_patch AS p

SET quantity = r.new_sale_quantity

FROM catalog_sale_quantity_reconcile r

WHERE p.cs_order_number = r.cs_order_number
  AND p.cs_item_sk = r.cs_item_sk;


/* ============================================================
   4. 수정 후 전수 검증
   ============================================================ */

WITH effective_returns AS (
    SELECT
        cr.cr_order_number,
        cr.cr_item_sk,

        COALESCE(
            cr.cr_return_quantity,
            e.recovered_return_quantity
        ) AS effective_return_quantity

    FROM raw.catalog_returns cr

    LEFT JOIN catalog_exact_return_quantity e
      ON e.cr_order_number = cr.cr_order_number
     AND e.cr_item_sk = cr.cr_item_sk
),

effective_sales AS (
    SELECT
        cs.cs_order_number,
        cs.cs_item_sk,

        COALESCE(
            cs.cs_quantity,
            p.quantity
        ) AS effective_sale_quantity

    FROM raw.catalog_sales cs

    LEFT JOIN catalog_outbound_patch p
      ON p.cs_order_number = cs.cs_order_number
     AND p.cs_item_sk = cs.cs_item_sk
),

integrity AS (
    SELECT
        COUNT(*) FILTER (
            WHERE er.effective_return_quantity IS NOT NULL
              AND es.effective_sale_quantity IS NOT NULL
              AND er.effective_return_quantity
                    > es.effective_sale_quantity
        ) AS return_gt_sale_after

    FROM effective_returns er

    JOIN effective_sales es
      ON es.cs_order_number = er.cr_order_number
     AND es.cs_item_sk = er.cr_item_sk
)

SELECT
    'reconcile_candidate_rows' AS check_name,
    COUNT(*) AS value
FROM catalog_sale_quantity_reconcile

UNION ALL

SELECT
    'reconcile_changed_rows',
    COUNT(*) FILTER (
        WHERE old_sale_quantity <> new_sale_quantity
    )
FROM catalog_sale_quantity_reconcile

UNION ALL

SELECT
    'reconcile_gt_sale_before',
    COUNT(*) FILTER (
        WHERE recovered_return_quantity > old_sale_quantity
    )
FROM catalog_sale_quantity_reconcile

UNION ALL

SELECT
    'reconcile_gt_sale_after',
    COUNT(*) FILTER (
        WHERE recovered_return_quantity > new_sale_quantity
    )
FROM catalog_sale_quantity_reconcile

UNION ALL

SELECT
    'catalog_all_known_return_gt_sale',
    return_gt_sale_after
FROM integrity

UNION ALL

SELECT
    'patch_quantity_null',
    COUNT(*) FILTER (
        WHERE quantity IS NULL
    )
FROM catalog_outbound_patch

UNION ALL

SELECT
    'patch_quantity_out_of_range',
    COUNT(*) FILTER (
        WHERE quantity NOT BETWEEN 1 AND 100
    )
FROM catalog_outbound_patch;

CHECKPOINT;
