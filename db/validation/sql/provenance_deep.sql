-- Data Freeze v1 - Deep provenance validation
-- Scope: PROV-003..PROV-006 only
-- Purpose: independently recompute provenance-sensitive values from raw data
--          and verify final business-policy warehouse behavior.
-- Notes:
--   * Non-patch canonical rows are direct raw projections by view construction.
--   * Canonical coverage / missing-patch coverage belongs to SAL/RET domain checks.
--   * BUSINESS_POLICY versions are frozen here at dataset level for Data Freeze v1.

SET preserve_insertion_order = false;
SET memory_limit = '8GB';
SET temp_directory = 'D:/logistics-data/curated/tmp';

ATTACH 'D:/logistics-data/raw/tpcds-sf100.db' AS raw (READ_ONLY);

CREATE OR REPLACE MACRO stable_u60(k) AS (
    CAST(
        '0x' || substr(sha256(CAST(k AS VARCHAR)), 1, 15)
        AS UBIGINT
    )
);

CREATE OR REPLACE MACRO stable_between(k, lo, hi) AS (
    CASE
        WHEN hi < lo THEN NULL
        ELSE lo + (stable_u60(k) % (hi - lo + 1))
    END
);

/* -------------------------------------------------------------------------
   Shared independent recovery: return quantity from raw monetary relations
   ------------------------------------------------------------------------- */

CREATE OR REPLACE TEMP TABLE prov_catalog_return_exact AS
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
            THEN CAST(ROUND(cr_return_amount / cs_sales_price) AS INTEGER)
        END AS qa,
        CASE
            WHEN cr_return_amt_inc_tax IS NOT NULL
             AND cr_return_tax IS NOT NULL
             AND cs_sales_price IS NOT NULL
             AND cs_sales_price <> 0
            THEN CAST(ROUND((cr_return_amt_inc_tax - cr_return_tax) / cs_sales_price) AS INTEGER)
        END AS qb,
        CASE
            WHEN cr_refunded_cash IS NOT NULL
             AND cr_reversed_charge IS NOT NULL
             AND cr_store_credit IS NOT NULL
             AND cs_sales_price IS NOT NULL
             AND cs_sales_price <> 0
            THEN CAST(ROUND((cr_refunded_cash + cr_reversed_charge + cr_store_credit) / cs_sales_price) AS INTEGER)
        END AS qc
    FROM base
),
validated AS (
    SELECT
        *,
        CASE WHEN qa BETWEEN 1 AND 100 AND cs_sales_price * qa = cr_return_amount
             THEN qa END AS va,
        CASE WHEN qb BETWEEN 1 AND 100 AND cs_sales_price * qb = cr_return_amt_inc_tax - cr_return_tax
             THEN qb END AS vb,
        CASE WHEN qc BETWEEN 1 AND 100 AND cs_sales_price * qc = cr_refunded_cash + cr_reversed_charge + cr_store_credit
             THEN qc END AS vc
    FROM candidates
)
SELECT
    cr_order_number,
    cr_item_sk,
    COALESCE(va, vb, vc) AS recovered_return_quantity
FROM validated
WHERE COALESCE(va, vb, vc) IS NOT NULL;

CREATE OR REPLACE TEMP TABLE prov_web_return_exact AS
WITH base AS (
    SELECT
        wr.wr_order_number,
        wr.wr_item_sk,
        wr.wr_return_amt,
        wr.wr_return_amt_inc_tax,
        wr.wr_return_tax,
        wr.wr_refunded_cash,
        wr.wr_reversed_charge,
        wr.wr_account_credit,
        ws.ws_sales_price
    FROM raw.web_returns wr
    JOIN raw.web_sales ws
      ON ws.ws_order_number = wr.wr_order_number
     AND ws.ws_item_sk = wr.wr_item_sk
    WHERE wr.wr_return_quantity IS NULL
),
candidates AS (
    SELECT
        *,
        CASE
            WHEN wr_return_amt IS NOT NULL
             AND ws_sales_price IS NOT NULL
             AND ws_sales_price <> 0
            THEN CAST(ROUND(wr_return_amt / ws_sales_price) AS INTEGER)
        END AS qa,
        CASE
            WHEN wr_return_amt_inc_tax IS NOT NULL
             AND wr_return_tax IS NOT NULL
             AND ws_sales_price IS NOT NULL
             AND ws_sales_price <> 0
            THEN CAST(ROUND((wr_return_amt_inc_tax - wr_return_tax) / ws_sales_price) AS INTEGER)
        END AS qb,
        CASE
            WHEN wr_refunded_cash IS NOT NULL
             AND wr_reversed_charge IS NOT NULL
             AND wr_account_credit IS NOT NULL
             AND ws_sales_price IS NOT NULL
             AND ws_sales_price <> 0
            THEN CAST(ROUND((wr_refunded_cash + wr_reversed_charge + wr_account_credit) / ws_sales_price) AS INTEGER)
        END AS qc
    FROM base
),
validated AS (
    SELECT
        *,
        CASE WHEN qa BETWEEN 1 AND 100 AND ws_sales_price * qa = wr_return_amt
             THEN qa END AS va,
        CASE WHEN qb BETWEEN 1 AND 100 AND ws_sales_price * qb = wr_return_amt_inc_tax - wr_return_tax
             THEN qb END AS vb,
        CASE WHEN qc BETWEEN 1 AND 100 AND ws_sales_price * qc = wr_refunded_cash + wr_reversed_charge + wr_account_credit
             THEN qc END AS vc
    FROM candidates
)
SELECT
    wr_order_number,
    wr_item_sk,
    COALESCE(va, vb, vc) AS recovered_return_quantity
FROM validated
WHERE COALESCE(va, vb, vc) IS NOT NULL;

/* -------------------------------------------------------------------------
   Independent sales quantity recomputation
   ------------------------------------------------------------------------- */

CREATE OR REPLACE TEMP TABLE prov_catalog_sales_qty AS
WITH base AS (
    SELECT
        p.cs_order_number,
        p.cs_item_sk,
        p.quantity_source,
        p.quantity AS actual_quantity,
        s.cs_quantity AS quantity_original,
        s.cs_sales_price,
        s.cs_wholesale_cost,
        s.cs_list_price,
        s.cs_ext_sales_price,
        s.cs_ext_wholesale_cost,
        s.cs_ext_list_price,
        s.cs_ext_discount_amt,
        s.cs_coupon_amt,
        s.cs_net_paid,
        s.cs_net_paid_inc_ship,
        s.cs_net_paid_inc_tax,
        s.cs_net_paid_inc_ship_tax,
        s.cs_ext_ship_cost,
        s.cs_ext_tax,
        s.cs_net_profit,
        cr.cr_return_quantity,
        er.recovered_return_quantity,
        s.cs_net_paid AS np0,
        CASE WHEN s.cs_ext_sales_price IS NOT NULL AND s.cs_coupon_amt IS NOT NULL
             THEN s.cs_ext_sales_price - s.cs_coupon_amt END AS np1,
        CASE WHEN s.cs_ext_list_price IS NOT NULL AND s.cs_ext_discount_amt IS NOT NULL AND s.cs_coupon_amt IS NOT NULL
             THEN s.cs_ext_list_price - s.cs_ext_discount_amt - s.cs_coupon_amt END AS np2,
        CASE WHEN s.cs_net_paid_inc_ship IS NOT NULL AND s.cs_ext_ship_cost IS NOT NULL
             THEN s.cs_net_paid_inc_ship - s.cs_ext_ship_cost END AS np3,
        CASE WHEN s.cs_net_paid_inc_tax IS NOT NULL AND s.cs_ext_tax IS NOT NULL
             THEN s.cs_net_paid_inc_tax - s.cs_ext_tax END AS np4,
        CASE WHEN s.cs_net_paid_inc_ship_tax IS NOT NULL AND s.cs_ext_ship_cost IS NOT NULL AND s.cs_ext_tax IS NOT NULL
             THEN s.cs_net_paid_inc_ship_tax - s.cs_ext_ship_cost - s.cs_ext_tax END AS np5,
        CASE WHEN s.cs_net_paid_inc_ship IS NOT NULL AND s.cs_net_paid_inc_tax IS NOT NULL AND s.cs_net_paid_inc_ship_tax IS NOT NULL
             THEN s.cs_net_paid_inc_ship + s.cs_net_paid_inc_tax - s.cs_net_paid_inc_ship_tax END AS np6,
        CASE WHEN s.cs_net_profit IS NOT NULL AND s.cs_ext_wholesale_cost IS NOT NULL
             THEN s.cs_net_profit + s.cs_ext_wholesale_cost END AS np7
    FROM catalog_outbound_patch p
    JOIN raw.catalog_sales s
      ON s.cs_order_number = p.cs_order_number
     AND s.cs_item_sk = p.cs_item_sk
    LEFT JOIN raw.catalog_returns cr
      ON cr.cr_order_number = p.cs_order_number
     AND cr.cr_item_sk = p.cs_item_sk
    LEFT JOIN prov_catalog_return_exact er
      ON er.cr_order_number = p.cs_order_number
     AND er.cr_item_sk = p.cs_item_sk
    WHERE p.quantity_source IN ('EXACT_RECOVERY', 'DETERMINISTIC_ENRICHMENT')
),
s1 AS (
    SELECT *, COALESCE(np0, np1, np2, np3, np4, np5, np6, np7) AS np
    FROM base
),
s2 AS (
    SELECT
        *,
        COALESCE(
            cs_ext_sales_price,
            CASE WHEN np IS NOT NULL AND cs_coupon_amt IS NOT NULL THEN np + cs_coupon_amt END,
            CASE WHEN cs_ext_list_price IS NOT NULL AND cs_ext_discount_amt IS NOT NULL THEN cs_ext_list_price - cs_ext_discount_amt END
        ) AS es,
        COALESCE(
            cs_ext_wholesale_cost,
            CASE WHEN np IS NOT NULL AND cs_net_profit IS NOT NULL THEN np - cs_net_profit END
        ) AS ew
    FROM s1
),
s3 AS (
    SELECT
        *,
        COALESCE(
            cs_ext_list_price,
            CASE WHEN es IS NOT NULL AND cs_ext_discount_amt IS NOT NULL THEN es + cs_ext_discount_amt END
        ) AS el
    FROM s2
),
candidates AS (
    SELECT
        *,
        CASE WHEN es IS NOT NULL AND cs_sales_price IS NOT NULL AND cs_sales_price <> 0
             THEN CAST(ROUND(es / cs_sales_price) AS INTEGER) END AS qa,
        CASE WHEN ew IS NOT NULL AND cs_wholesale_cost IS NOT NULL AND cs_wholesale_cost <> 0
             THEN CAST(ROUND(ew / cs_wholesale_cost) AS INTEGER) END AS qb,
        CASE WHEN el IS NOT NULL AND cs_list_price IS NOT NULL AND cs_list_price <> 0
             THEN CAST(ROUND(el / cs_list_price) AS INTEGER) END AS qc,
        CASE WHEN cs_ext_discount_amt IS NOT NULL AND cs_list_price IS NOT NULL AND cs_sales_price IS NOT NULL
                   AND cs_list_price <> cs_sales_price
             THEN CAST(ROUND(cs_ext_discount_amt / (cs_list_price - cs_sales_price)) AS INTEGER) END AS qd,
        CASE WHEN cs_net_profit IS NOT NULL AND cs_coupon_amt IS NOT NULL AND cs_sales_price IS NOT NULL
                   AND cs_wholesale_cost IS NOT NULL AND cs_sales_price <> cs_wholesale_cost
             THEN CAST(ROUND((cs_net_profit + cs_coupon_amt) / (cs_sales_price - cs_wholesale_cost)) AS INTEGER) END AS qe,
        CASE WHEN cs_net_profit IS NOT NULL AND cs_coupon_amt IS NOT NULL AND cs_ext_discount_amt IS NOT NULL
                   AND cs_list_price IS NOT NULL AND cs_wholesale_cost IS NOT NULL AND cs_list_price <> cs_wholesale_cost
             THEN CAST(ROUND((cs_net_profit + cs_coupon_amt + cs_ext_discount_amt) / (cs_list_price - cs_wholesale_cost)) AS INTEGER) END AS qf
    FROM s3
),
validated AS (
    SELECT
        *,
        CASE WHEN qa BETWEEN 1 AND 100 AND cs_sales_price * qa = es THEN qa END AS va,
        CASE WHEN qb BETWEEN 1 AND 100 AND cs_wholesale_cost * qb = ew THEN qb END AS vb,
        CASE WHEN qc BETWEEN 1 AND 100 AND cs_list_price * qc = el THEN qc END AS vc,
        CASE WHEN qd BETWEEN 1 AND 100 AND (cs_list_price - cs_sales_price) * qd = cs_ext_discount_amt THEN qd END AS vd,
        CASE WHEN qe BETWEEN 1 AND 100 AND (cs_sales_price - cs_wholesale_cost) * qe = cs_net_profit + cs_coupon_amt THEN qe END AS ve,
        CASE WHEN qf BETWEEN 1 AND 100 AND (cs_list_price - cs_wholesale_cost) * qf = cs_net_profit + cs_coupon_amt + cs_ext_discount_amt THEN qf END AS vf
    FROM candidates
),
resolved AS (
    SELECT *, COALESCE(va, vb, vc, vd, ve, vf) AS recovered_quantity
    FROM validated
)
SELECT
    cs_order_number,
    cs_item_sk,
    quantity_source,
    actual_quantity,
    CASE
        WHEN quantity_source = 'EXACT_RECOVERY'
            THEN recovered_quantity
        WHEN quantity_source = 'DETERMINISTIC_ENRICHMENT'
            THEN CAST(stable_between(
                'catalog|' || cs_order_number || '|' || cs_item_sk || '|sale_quantity|v1',
                COALESCE(cr_return_quantity, recovered_return_quantity, 1),
                100
            ) AS INTEGER)
    END AS expected_quantity
FROM resolved;

CREATE OR REPLACE TEMP TABLE prov_web_sales_qty AS
WITH base AS (
    SELECT
        p.ws_order_number,
        p.ws_item_sk,
        p.quantity_source,
        p.quantity AS actual_quantity,
        s.ws_quantity AS quantity_original,
        s.ws_sales_price,
        s.ws_wholesale_cost,
        s.ws_list_price,
        s.ws_ext_sales_price,
        s.ws_ext_wholesale_cost,
        s.ws_ext_list_price,
        s.ws_ext_discount_amt,
        s.ws_coupon_amt,
        s.ws_net_paid,
        s.ws_net_paid_inc_ship,
        s.ws_net_paid_inc_tax,
        s.ws_net_paid_inc_ship_tax,
        s.ws_ext_ship_cost,
        s.ws_ext_tax,
        s.ws_net_profit,
        wr.wr_return_quantity,
        s.ws_net_paid AS np0,
        CASE WHEN s.ws_ext_sales_price IS NOT NULL AND s.ws_coupon_amt IS NOT NULL
             THEN s.ws_ext_sales_price - s.ws_coupon_amt END AS np1,
        CASE WHEN s.ws_ext_list_price IS NOT NULL AND s.ws_ext_discount_amt IS NOT NULL AND s.ws_coupon_amt IS NOT NULL
             THEN s.ws_ext_list_price - s.ws_ext_discount_amt - s.ws_coupon_amt END AS np2,
        CASE WHEN s.ws_net_paid_inc_ship IS NOT NULL AND s.ws_ext_ship_cost IS NOT NULL
             THEN s.ws_net_paid_inc_ship - s.ws_ext_ship_cost END AS np3,
        CASE WHEN s.ws_net_paid_inc_tax IS NOT NULL AND s.ws_ext_tax IS NOT NULL
             THEN s.ws_net_paid_inc_tax - s.ws_ext_tax END AS np4,
        CASE WHEN s.ws_net_paid_inc_ship_tax IS NOT NULL AND s.ws_ext_ship_cost IS NOT NULL AND s.ws_ext_tax IS NOT NULL
             THEN s.ws_net_paid_inc_ship_tax - s.ws_ext_ship_cost - s.ws_ext_tax END AS np5,
        CASE WHEN s.ws_net_paid_inc_ship IS NOT NULL AND s.ws_net_paid_inc_tax IS NOT NULL AND s.ws_net_paid_inc_ship_tax IS NOT NULL
             THEN s.ws_net_paid_inc_ship + s.ws_net_paid_inc_tax - s.ws_net_paid_inc_ship_tax END AS np6,
        CASE WHEN s.ws_net_profit IS NOT NULL AND s.ws_ext_wholesale_cost IS NOT NULL
             THEN s.ws_net_profit + s.ws_ext_wholesale_cost END AS np7
    FROM web_outbound_patch p
    JOIN raw.web_sales s
      ON s.ws_order_number = p.ws_order_number
     AND s.ws_item_sk = p.ws_item_sk
    LEFT JOIN raw.web_returns wr
      ON wr.wr_order_number = p.ws_order_number
     AND wr.wr_item_sk = p.ws_item_sk
    WHERE p.quantity_source IN ('EXACT_RECOVERY', 'DETERMINISTIC_ENRICHMENT')
),
s1 AS (
    SELECT *, COALESCE(np0, np1, np2, np3, np4, np5, np6, np7) AS np
    FROM base
),
s2 AS (
    SELECT
        *,
        COALESCE(
            ws_ext_sales_price,
            CASE WHEN np IS NOT NULL AND ws_coupon_amt IS NOT NULL THEN np + ws_coupon_amt END,
            CASE WHEN ws_ext_list_price IS NOT NULL AND ws_ext_discount_amt IS NOT NULL THEN ws_ext_list_price - ws_ext_discount_amt END
        ) AS es,
        COALESCE(
            ws_ext_wholesale_cost,
            CASE WHEN np IS NOT NULL AND ws_net_profit IS NOT NULL THEN np - ws_net_profit END
        ) AS ew
    FROM s1
),
s3 AS (
    SELECT
        *,
        COALESCE(
            ws_ext_list_price,
            CASE WHEN es IS NOT NULL AND ws_ext_discount_amt IS NOT NULL THEN es + ws_ext_discount_amt END
        ) AS el
    FROM s2
),
candidates AS (
    SELECT
        *,
        CASE WHEN es IS NOT NULL AND ws_sales_price IS NOT NULL AND ws_sales_price <> 0
             THEN CAST(ROUND(es / ws_sales_price) AS INTEGER) END AS qa,
        CASE WHEN ew IS NOT NULL AND ws_wholesale_cost IS NOT NULL AND ws_wholesale_cost <> 0
             THEN CAST(ROUND(ew / ws_wholesale_cost) AS INTEGER) END AS qb,
        CASE WHEN el IS NOT NULL AND ws_list_price IS NOT NULL AND ws_list_price <> 0
             THEN CAST(ROUND(el / ws_list_price) AS INTEGER) END AS qc,
        CASE WHEN ws_ext_discount_amt IS NOT NULL AND ws_list_price IS NOT NULL AND ws_sales_price IS NOT NULL
                   AND ws_list_price <> ws_sales_price
             THEN CAST(ROUND(ws_ext_discount_amt / (ws_list_price - ws_sales_price)) AS INTEGER) END AS qd,
        CASE WHEN ws_net_profit IS NOT NULL AND ws_coupon_amt IS NOT NULL AND ws_sales_price IS NOT NULL
                   AND ws_wholesale_cost IS NOT NULL AND ws_sales_price <> ws_wholesale_cost
             THEN CAST(ROUND((ws_net_profit + ws_coupon_amt) / (ws_sales_price - ws_wholesale_cost)) AS INTEGER) END AS qe,
        CASE WHEN ws_net_profit IS NOT NULL AND ws_coupon_amt IS NOT NULL AND ws_ext_discount_amt IS NOT NULL
                   AND ws_list_price IS NOT NULL AND ws_wholesale_cost IS NOT NULL AND ws_list_price <> ws_wholesale_cost
             THEN CAST(ROUND((ws_net_profit + ws_coupon_amt + ws_ext_discount_amt) / (ws_list_price - ws_wholesale_cost)) AS INTEGER) END AS qf
    FROM s3
),
validated AS (
    SELECT
        *,
        CASE WHEN qa BETWEEN 1 AND 100 AND ws_sales_price * qa = es THEN qa END AS va,
        CASE WHEN qb BETWEEN 1 AND 100 AND ws_wholesale_cost * qb = ew THEN qb END AS vb,
        CASE WHEN qc BETWEEN 1 AND 100 AND ws_list_price * qc = el THEN qc END AS vc,
        CASE WHEN qd BETWEEN 1 AND 100 AND (ws_list_price - ws_sales_price) * qd = ws_ext_discount_amt THEN qd END AS vd,
        CASE WHEN qe BETWEEN 1 AND 100 AND (ws_sales_price - ws_wholesale_cost) * qe = ws_net_profit + ws_coupon_amt THEN qe END AS ve,
        CASE WHEN qf BETWEEN 1 AND 100 AND (ws_list_price - ws_wholesale_cost) * qf = ws_net_profit + ws_coupon_amt + ws_ext_discount_amt THEN qf END AS vf
    FROM candidates
),
resolved AS (
    SELECT *, COALESCE(va, vb, vc, vd, ve, vf) AS recovered_quantity
    FROM validated
)
SELECT
    ws_order_number,
    ws_item_sk,
    quantity_source,
    actual_quantity,
    CASE
        WHEN quantity_source = 'EXACT_RECOVERY'
            THEN recovered_quantity
        WHEN quantity_source = 'DETERMINISTIC_ENRICHMENT'
            THEN CAST(stable_between(
                'web|' || ws_order_number || '|' || ws_item_sk || '|sale_quantity|v1',
                COALESCE(wr_return_quantity, 1),
                100
            ) AS INTEGER)
    END AS expected_quantity
FROM resolved;

/* -------------------------------------------------------------------------
   Independent sold-date exact recovery
   ------------------------------------------------------------------------- */

CREATE OR REPLACE TEMP TABLE prov_catalog_sold_exact AS
WITH target_orders AS (
    SELECT DISTINCT cs_order_number
    FROM catalog_outbound_patch
    WHERE sold_date_source = 'EXACT_RECOVERY'
),
order_dates AS (
    SELECT s.cs_order_number, MAX(s.cs_sold_date_sk) AS expected_sold_date_sk
    FROM raw.catalog_sales s
    JOIN target_orders t ON t.cs_order_number = s.cs_order_number
    WHERE s.cs_sold_date_sk IS NOT NULL
    GROUP BY s.cs_order_number
)
SELECT p.cs_order_number, p.cs_item_sk, p.sold_date_sk AS actual_sold_date_sk, o.expected_sold_date_sk
FROM catalog_outbound_patch p
LEFT JOIN order_dates o ON o.cs_order_number = p.cs_order_number
WHERE p.sold_date_source = 'EXACT_RECOVERY';

CREATE OR REPLACE TEMP TABLE prov_web_sold_exact AS
WITH target_orders AS (
    SELECT DISTINCT ws_order_number
    FROM web_outbound_patch
    WHERE sold_date_source = 'EXACT_RECOVERY'
),
order_dates AS (
    SELECT s.ws_order_number, MAX(s.ws_sold_date_sk) AS expected_sold_date_sk
    FROM raw.web_sales s
    JOIN target_orders t ON t.ws_order_number = s.ws_order_number
    WHERE s.ws_sold_date_sk IS NOT NULL
    GROUP BY s.ws_order_number
)
SELECT p.ws_order_number, p.ws_item_sk, p.sold_date_sk AS actual_sold_date_sk, o.expected_sold_date_sk
FROM web_outbound_patch p
LEFT JOIN order_dates o ON o.ws_order_number = p.ws_order_number
WHERE p.sold_date_source = 'EXACT_RECOVERY';

/* -------------------------------------------------------------------------
   Independent ship-date exact / deterministic recomputation
   ------------------------------------------------------------------------- */

CREATE OR REPLACE TEMP TABLE prov_catalog_ship AS
WITH base AS (
    SELECT
        p.cs_order_number,
        p.cs_item_sk,
        p.ship_date_source,
        p.ship_date_sk AS actual_ship_date_sk,
        sold.d_date AS sold_date,
        ret.d_date AS return_date
    FROM catalog_outbound_patch p
    LEFT JOIN raw.catalog_returns cr
      ON cr.cr_order_number = p.cs_order_number
     AND cr.cr_item_sk = p.cs_item_sk
    LEFT JOIN raw.date_dim sold ON sold.d_date_sk = p.sold_date_sk
    LEFT JOIN raw.date_dim ret ON ret.d_date_sk = cr.cr_returned_date_sk
    WHERE p.ship_date_source IN ('EXACT_RECOVERY', 'DETERMINISTIC_ENRICHMENT')
),
bounds AS (
    SELECT
        *,
        CASE WHEN return_date IS NULL
             THEN sold_date + 2
             ELSE GREATEST(sold_date + 2, return_date - 180)
        END AS ship_min,
        CASE WHEN return_date IS NULL
             THEN sold_date + 90
             ELSE LEAST(sold_date + 90, return_date - 4)
        END AS ship_max
    FROM base
),
expected AS (
    SELECT
        *,
        CASE
            WHEN ship_date_source = 'EXACT_RECOVERY' AND ship_min = ship_max
                THEN ship_min
            WHEN ship_date_source = 'DETERMINISTIC_ENRICHMENT' AND ship_min < ship_max
                THEN ship_min + CAST(stable_between(
                    'catalog|' || cs_order_number || '|' || cs_item_sk || '|ship_date|v1',
                    0,
                    DATE_DIFF('day', ship_min, ship_max)
                ) AS INTEGER)
            ELSE NULL
        END AS expected_ship_date
    FROM bounds
)
SELECT
    e.cs_order_number,
    e.cs_item_sk,
    e.ship_date_source,
    e.actual_ship_date_sk,
    d.d_date_sk AS expected_ship_date_sk
FROM expected e
LEFT JOIN raw.date_dim d ON d.d_date = e.expected_ship_date;

CREATE OR REPLACE TEMP TABLE prov_web_ship AS
WITH base AS (
    SELECT
        p.ws_order_number,
        p.ws_item_sk,
        p.ship_date_source,
        p.ship_date_sk AS actual_ship_date_sk,
        sold.d_date AS sold_date,
        ret.d_date AS return_date
    FROM web_outbound_patch p
    LEFT JOIN raw.web_returns wr
      ON wr.wr_order_number = p.ws_order_number
     AND wr.wr_item_sk = p.ws_item_sk
    LEFT JOIN raw.date_dim sold ON sold.d_date_sk = p.sold_date_sk
    LEFT JOIN raw.date_dim ret ON ret.d_date_sk = wr.wr_returned_date_sk
    WHERE p.ship_date_source IN ('EXACT_RECOVERY', 'DETERMINISTIC_ENRICHMENT')
),
bounds AS (
    SELECT
        *,
        CASE WHEN return_date IS NULL
             THEN sold_date + 1
             ELSE GREATEST(sold_date + 1, return_date - 240)
        END AS ship_min,
        CASE WHEN return_date IS NULL
             THEN sold_date + 120
             ELSE LEAST(sold_date + 120, return_date - 2)
        END AS ship_max
    FROM base
),
expected AS (
    SELECT
        *,
        CASE
            WHEN ship_date_source = 'EXACT_RECOVERY' AND ship_min = ship_max
                THEN ship_min
            WHEN ship_date_source = 'DETERMINISTIC_ENRICHMENT' AND ship_min < ship_max
                THEN ship_min + CAST(stable_between(
                    'web|' || ws_order_number || '|' || ws_item_sk || '|ship_date|v1',
                    0,
                    DATE_DIFF('day', ship_min, ship_max)
                ) AS INTEGER)
            ELSE NULL
        END AS expected_ship_date
    FROM bounds
)
SELECT
    e.ws_order_number,
    e.ws_item_sk,
    e.ship_date_source,
    e.actual_ship_date_sk,
    d.d_date_sk AS expected_ship_date_sk
FROM expected e
LEFT JOIN raw.date_dim d ON d.d_date = e.expected_ship_date;

/* -------------------------------------------------------------------------
   Component results
   ------------------------------------------------------------------------- */

CREATE OR REPLACE TEMP TABLE prov_component_results AS

-- PROV-003: only patch rows can override a raw value. If a patched field is
-- labeled ORIGINAL, the stored patch value must still equal raw.
SELECT 'PROV-003' AS check_id, 'catalog_sales_original' AS component,
       SUM(
           CASE WHEN p.sold_date_source = 'ORIGINAL' AND p.sold_date_sk IS DISTINCT FROM s.cs_sold_date_sk THEN 1 ELSE 0 END
         + CASE WHEN p.ship_date_source = 'ORIGINAL' AND p.ship_date_sk IS DISTINCT FROM s.cs_ship_date_sk THEN 1 ELSE 0 END
         + CASE WHEN p.warehouse_source = 'ORIGINAL' AND p.warehouse_sk IS DISTINCT FROM s.cs_warehouse_sk THEN 1 ELSE 0 END
         + CASE WHEN p.quantity_source = 'ORIGINAL' AND p.quantity IS DISTINCT FROM s.cs_quantity THEN 1 ELSE 0 END
       )::HUGEINT AS mismatch_count
FROM catalog_outbound_patch p
JOIN raw.catalog_sales s
  ON s.cs_order_number = p.cs_order_number
 AND s.cs_item_sk = p.cs_item_sk

UNION ALL
SELECT 'PROV-003', 'web_sales_original',
       SUM(
           CASE WHEN p.sold_date_source = 'ORIGINAL' AND p.sold_date_sk IS DISTINCT FROM s.ws_sold_date_sk THEN 1 ELSE 0 END
         + CASE WHEN p.ship_date_source = 'ORIGINAL' AND p.ship_date_sk IS DISTINCT FROM s.ws_ship_date_sk THEN 1 ELSE 0 END
         + CASE WHEN p.warehouse_source = 'ORIGINAL' AND p.warehouse_sk IS DISTINCT FROM s.ws_warehouse_sk THEN 1 ELSE 0 END
         + CASE WHEN p.quantity_source = 'ORIGINAL' AND p.quantity IS DISTINCT FROM s.ws_quantity THEN 1 ELSE 0 END
       )::HUGEINT
FROM web_outbound_patch p
JOIN raw.web_sales s
  ON s.ws_order_number = p.ws_order_number
 AND s.ws_item_sk = p.ws_item_sk

UNION ALL
SELECT 'PROV-003', 'catalog_returns_original',
       SUM(
           CASE WHEN p.return_quantity_source = 'ORIGINAL' AND p.return_quantity IS DISTINCT FROM r.cr_return_quantity THEN 1 ELSE 0 END
         + CASE WHEN p.return_warehouse_source = 'ORIGINAL' AND p.return_warehouse_sk IS DISTINCT FROM r.cr_warehouse_sk THEN 1 ELSE 0 END
       )::HUGEINT
FROM catalog_returns_patch p
JOIN raw.catalog_returns r
  ON r.cr_order_number = p.cr_order_number
 AND r.cr_item_sk = p.cr_item_sk

UNION ALL
SELECT 'PROV-003', 'web_returns_original',
       SUM(
           CASE WHEN p.return_date_source = 'ORIGINAL' AND p.return_date_sk IS DISTINCT FROM r.wr_returned_date_sk THEN 1 ELSE 0 END
         + CASE WHEN p.return_quantity_source = 'ORIGINAL' AND p.return_quantity IS DISTINCT FROM r.wr_return_quantity THEN 1 ELSE 0 END
       )::HUGEINT
FROM web_returns_patch p
JOIN raw.web_returns r
  ON r.wr_order_number = p.wr_order_number
 AND r.wr_item_sk = p.wr_item_sk

-- PROV-004: independent exact-recovery replay.
UNION ALL
SELECT 'PROV-004', 'catalog_sales_sold_date_exact',
       COUNT(*) FILTER (WHERE actual_sold_date_sk IS DISTINCT FROM expected_sold_date_sk)::HUGEINT
FROM prov_catalog_sold_exact

UNION ALL
SELECT 'PROV-004', 'web_sales_sold_date_exact',
       COUNT(*) FILTER (WHERE actual_sold_date_sk IS DISTINCT FROM expected_sold_date_sk)::HUGEINT
FROM prov_web_sold_exact

UNION ALL
SELECT 'PROV-004', 'catalog_sales_quantity_exact',
       COUNT(*) FILTER (
           WHERE quantity_source = 'EXACT_RECOVERY'
             AND actual_quantity IS DISTINCT FROM expected_quantity
       )::HUGEINT
FROM prov_catalog_sales_qty

UNION ALL
SELECT 'PROV-004', 'web_sales_quantity_exact',
       COUNT(*) FILTER (
           WHERE quantity_source = 'EXACT_RECOVERY'
             AND actual_quantity IS DISTINCT FROM expected_quantity
       )::HUGEINT
FROM prov_web_sales_qty

UNION ALL
SELECT 'PROV-004', 'catalog_sales_ship_date_exact',
       COUNT(*) FILTER (
           WHERE ship_date_source = 'EXACT_RECOVERY'
             AND actual_ship_date_sk IS DISTINCT FROM expected_ship_date_sk
       )::HUGEINT
FROM prov_catalog_ship

UNION ALL
SELECT 'PROV-004', 'web_sales_ship_date_exact',
       COUNT(*) FILTER (
           WHERE ship_date_source = 'EXACT_RECOVERY'
             AND actual_ship_date_sk IS DISTINCT FROM expected_ship_date_sk
       )::HUGEINT
FROM prov_web_ship

UNION ALL
SELECT 'PROV-004', 'catalog_return_quantity_exact',
       COUNT(*) FILTER (
           WHERE c.cr_return_quantity_source = 'EXACT_RECOVERY'
             AND c.cr_return_quantity IS DISTINCT FROM e.recovered_return_quantity
       )::HUGEINT
FROM canonical_catalog_returns c
LEFT JOIN prov_catalog_return_exact e
  ON e.cr_order_number = c.cr_order_number
 AND e.cr_item_sk = c.cr_item_sk

UNION ALL
SELECT 'PROV-004', 'web_return_quantity_exact',
       COUNT(*) FILTER (
           WHERE c.wr_return_quantity_source = 'EXACT_RECOVERY'
             AND c.wr_return_quantity IS DISTINCT FROM e.recovered_return_quantity
       )::HUGEINT
FROM canonical_web_returns c
LEFT JOIN prov_web_return_exact e
  ON e.wr_order_number = c.wr_order_number
 AND e.wr_item_sk = c.wr_item_sk

-- PROV-005: deterministic enrichment replay.
UNION ALL
SELECT 'PROV-005', 'catalog_sales_warehouse_deterministic',
       COUNT(*) FILTER (
           WHERE warehouse_source = 'DETERMINISTIC_ENRICHMENT'
             AND warehouse_sk IS DISTINCT FROM CAST(stable_between(
                 'catalog|' || cs_order_number || '|' || cs_item_sk || '|warehouse|v1', 1, 15
             ) AS INTEGER)
       )::HUGEINT
FROM catalog_outbound_patch

UNION ALL
SELECT 'PROV-005', 'web_sales_warehouse_deterministic',
       COUNT(*) FILTER (
           WHERE warehouse_source = 'DETERMINISTIC_ENRICHMENT'
             AND warehouse_sk IS DISTINCT FROM CAST(stable_between(
                 'web|' || ws_order_number || '|' || ws_item_sk || '|warehouse|v1', 1, 15
             ) AS INTEGER)
       )::HUGEINT
FROM web_outbound_patch

UNION ALL
SELECT 'PROV-005', 'catalog_sales_quantity_deterministic',
       COUNT(*) FILTER (
           WHERE quantity_source = 'DETERMINISTIC_ENRICHMENT'
             AND actual_quantity IS DISTINCT FROM expected_quantity
       )::HUGEINT
FROM prov_catalog_sales_qty

UNION ALL
SELECT 'PROV-005', 'web_sales_quantity_deterministic',
       COUNT(*) FILTER (
           WHERE quantity_source = 'DETERMINISTIC_ENRICHMENT'
             AND actual_quantity IS DISTINCT FROM expected_quantity
       )::HUGEINT
FROM prov_web_sales_qty

UNION ALL
SELECT 'PROV-005', 'catalog_sales_ship_date_deterministic',
       COUNT(*) FILTER (
           WHERE ship_date_source = 'DETERMINISTIC_ENRICHMENT'
             AND actual_ship_date_sk IS DISTINCT FROM expected_ship_date_sk
       )::HUGEINT
FROM prov_catalog_ship

UNION ALL
SELECT 'PROV-005', 'web_sales_ship_date_deterministic',
       COUNT(*) FILTER (
           WHERE ship_date_source = 'DETERMINISTIC_ENRICHMENT'
             AND actual_ship_date_sk IS DISTINCT FROM expected_ship_date_sk
       )::HUGEINT
FROM prov_web_ship

UNION ALL
SELECT 'PROV-005', 'catalog_return_quantity_deterministic',
       COUNT(*) FILTER (
           WHERE c.cr_return_quantity_source = 'DETERMINISTIC_ENRICHMENT'
             AND c.cr_return_quantity IS DISTINCT FROM CAST(stable_between(
                 'catalog|' || c.cr_order_number || '|' || c.cr_item_sk || '|return_quantity|v1',
                 1,
                 s.cs_quantity
             ) AS INTEGER)
       )::HUGEINT
FROM canonical_catalog_returns c
JOIN canonical_catalog_sales s
  ON s.cs_order_number = c.cr_order_number
 AND s.cs_item_sk = c.cr_item_sk

UNION ALL
SELECT 'PROV-005', 'web_return_quantity_deterministic',
       COUNT(*) FILTER (
           WHERE c.wr_return_quantity_source = 'DETERMINISTIC_ENRICHMENT'
             AND c.wr_return_quantity IS DISTINCT FROM CAST(stable_between(
                 'web|' || c.wr_order_number || '|' || c.wr_item_sk || '|return_quantity|v1',
                 1,
                 s.ws_quantity
             ) AS INTEGER)
       )::HUGEINT
FROM canonical_web_returns c
JOIN canonical_web_sales s
  ON s.ws_order_number = c.wr_order_number
 AND s.ws_item_sk = c.wr_item_sk

UNION ALL
SELECT 'PROV-005', 'web_return_date_deterministic',
       COUNT(*) FILTER (
           WHERE c.wr_return_date_source = 'DETERMINISTIC_ENRICHMENT'
             AND c.wr_returned_date_sk IS DISTINCT FROM expected.d_date_sk
       )::HUGEINT
FROM canonical_web_returns c
JOIN canonical_web_sales s
  ON s.ws_order_number = c.wr_order_number
 AND s.ws_item_sk = c.wr_item_sk
JOIN raw.date_dim ship
  ON ship.d_date_sk = s.ws_ship_date_sk
LEFT JOIN raw.date_dim expected
  ON expected.d_date = ship.d_date + CAST(stable_between(
      'web|' || c.wr_order_number || '|' || c.wr_item_sk || '|return_date|v1', 2, 240
  ) AS INTEGER)

-- PROV-006: final BUSINESS_POLICY behavior + frozen policy metadata.
UNION ALL
SELECT 'PROV-006', 'catalog_return_warehouse_policy',
       COUNT(*) FILTER (
           WHERE (r.cr_warehouse_sk IS NULL AND (
                     c.cr_warehouse_source <> 'BUSINESS_POLICY_OUTBOUND_WAREHOUSE_FALLBACK'
                  OR c.cr_warehouse_sk IS DISTINCT FROM s.cs_warehouse_sk
                 ))
              OR (r.cr_warehouse_sk IS NOT NULL AND c.cr_warehouse_source <> 'ORIGINAL')
              OR c.cr_warehouse_source = 'DETERMINISTIC_ENRICHMENT'
       )::HUGEINT
FROM canonical_catalog_returns c
JOIN raw.catalog_returns r
  ON r.cr_order_number = c.cr_order_number
 AND r.cr_item_sk = c.cr_item_sk
JOIN canonical_catalog_sales s
  ON s.cs_order_number = c.cr_order_number
 AND s.cs_item_sk = c.cr_item_sk

UNION ALL
SELECT 'PROV-006', 'web_return_warehouse_policy',
       COUNT(*) FILTER (
           WHERE c.wr_return_warehouse_source <> 'BUSINESS_POLICY'
              OR c.wr_return_warehouse_sk IS DISTINCT FROM s.ws_warehouse_sk
       )::HUGEINT
FROM canonical_web_returns c
JOIN canonical_web_sales s
  ON s.ws_order_number = c.wr_order_number
 AND s.ws_item_sk = c.wr_item_sk

UNION ALL
SELECT 'PROV-006', 'policy_metadata',
       COUNT(*) FILTER (
           WHERE policy_id IS NULL OR policy_id = ''
              OR policy_version IS NULL OR policy_version = ''
       )::HUGEINT
FROM (
    VALUES
        ('CATALOG_RETURN_OUTBOUND_WAREHOUSE_FALLBACK', 'v1'),
        ('WEB_RETURN_OUTBOUND_WAREHOUSE', 'v1')
) AS policies(policy_id, policy_version);

/* -------------------------------------------------------------------------
   Final registry-level results: expected actual_value = 0 for all four.
   ------------------------------------------------------------------------- */

SELECT
    check_id,
    SUM(mismatch_count)::HUGEINT AS actual_value,
    CASE check_id
        WHEN 'PROV-003' THEN 'ORIGINAL patch values differ from raw source'
        WHEN 'PROV-004' THEN 'EXACT_RECOVERY differs from independent replay'
        WHEN 'PROV-005' THEN 'DETERMINISTIC_ENRICHMENT differs from stable-key replay'
        WHEN 'PROV-006' THEN 'BUSINESS_POLICY behavior or frozen policy metadata mismatch'
    END AS detail
FROM prov_component_results
GROUP BY check_id
ORDER BY check_id;

-- Diagnostic component output is intentionally emitted after the registry rows.
-- All component mismatch_count values should also be 0.
SELECT *
FROM prov_component_results
ORDER BY check_id, component;
