SET preserve_insertion_order = false;
SET memory_limit = '8GB';
SET temp_directory = 'D:/logistics-data/curated/tmp';

ATTACH 'D:/logistics-data/raw/tpcds-sf100.db' AS raw (READ_ONLY);


/* ============================================================
   1. OBSERVATION HORIZON
   ============================================================ */

DROP TABLE IF EXISTS demand_horizon;

CREATE TABLE demand_horizon AS
WITH dates AS (
    SELECT
        MIN(ship_date_sk) AS first_ship_date_sk,
        MAX(ship_date_sk) AS last_ship_date_sk

    FROM (
        SELECT cs_ship_date_sk AS ship_date_sk
        FROM canonical_catalog_sales

        UNION ALL

        SELECT ws_ship_date_sk
        FROM canonical_web_sales
    )
)

SELECT
    d.first_ship_date_sk,
    first_date.d_date AS first_ship_date,

    d.last_ship_date_sk,
    last_date.d_date AS last_ship_date,

    DATE_DIFF(
        'day',
        first_date.d_date,
        last_date.d_date
    ) + 1 AS horizon_days

FROM dates d

JOIN raw.date_dim first_date
  ON first_date.d_date_sk = d.first_ship_date_sk

JOIN raw.date_dim last_date
  ON last_date.d_date_sk = d.last_ship_date_sk;


/* ============================================================
   2. PRODUCT x WAREHOUSE DEMAND PROFILE
   ============================================================ */

DROP TABLE IF EXISTS outbound_demand_profile;

CREATE TABLE outbound_demand_profile AS
WITH current_item AS (
    SELECT
        i_item_sk AS current_item_sk,
        i_item_id

    FROM raw.item

    WHERE i_rec_end_date IS NULL
),

outbound AS (
    SELECT
        ci.current_item_sk,
        ci.i_item_id,

        cs.cs_warehouse_sk AS warehouse_sk,

        cs.cs_quantity AS quantity

    FROM canonical_catalog_sales cs

    JOIN raw.item hist
      ON hist.i_item_sk = cs.cs_item_sk

    JOIN current_item ci
      ON ci.i_item_id = hist.i_item_id


    UNION ALL


    SELECT
        ci.current_item_sk,
        ci.i_item_id,

        ws.ws_warehouse_sk,

        ws.ws_quantity

    FROM canonical_web_sales ws

    JOIN raw.item hist
      ON hist.i_item_sk = ws.ws_item_sk

    JOIN current_item ci
      ON ci.i_item_id = hist.i_item_id
),

aggregated AS (
    SELECT
        current_item_sk,
        i_item_id,
        warehouse_sk,

        COUNT(*) AS outbound_line_count,

        SUM(quantity) AS total_outbound_qty,

        SUM(
            CAST(quantity AS BIGINT)
            * CAST(quantity AS BIGINT)
        ) AS sum_quantity_squared

    FROM outbound

    GROUP BY
        current_item_sk,
        i_item_id,
        warehouse_sk
)

SELECT
    a.*,

    CAST(
        a.total_outbound_qty
        / CAST(h.horizon_days AS DOUBLE)
        AS DECIMAL(18,6)
    ) AS avg_daily_outbound_qty,

    h.horizon_days

FROM aggregated a

CROSS JOIN demand_horizon h;

CHECKPOINT;


/* ============================================================
   3. VALIDATION / PROFILE
   ============================================================ */

SELECT
    'profile_rows' AS metric,
    COUNT(*) AS value
FROM outbound_demand_profile

UNION ALL

SELECT
    'distinct_products',
    COUNT(DISTINCT current_item_sk)
FROM outbound_demand_profile

UNION ALL

SELECT
    'distinct_warehouses',
    COUNT(DISTINCT warehouse_sk)
FROM outbound_demand_profile

UNION ALL

SELECT
    'duplicate_product_warehouse',
    COUNT(*)
FROM (
    SELECT
        current_item_sk,
        warehouse_sk
    FROM outbound_demand_profile
    GROUP BY
        current_item_sk,
        warehouse_sk
    HAVING COUNT(*) > 1
)

UNION ALL

SELECT
    'quantity_null',
    COUNT(*) FILTER (
        WHERE total_outbound_qty IS NULL
    )
FROM outbound_demand_profile

UNION ALL

SELECT
    'quantity_nonpositive',
    COUNT(*) FILTER (
        WHERE total_outbound_qty <= 0
    )
FROM outbound_demand_profile;


SELECT * FROM demand_horizon;


SELECT
    MIN(avg_daily_outbound_qty) AS min_avg_daily,
    MEDIAN(avg_daily_outbound_qty) AS median_avg_daily,
    AVG(avg_daily_outbound_qty) AS mean_avg_daily,
    QUANTILE_CONT(avg_daily_outbound_qty, 0.90) AS p90_avg_daily,
    QUANTILE_CONT(avg_daily_outbound_qty, 0.99) AS p99_avg_daily,
    MAX(avg_daily_outbound_qty) AS max_avg_daily

FROM outbound_demand_profile;
