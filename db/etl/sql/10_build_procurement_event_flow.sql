SET preserve_insertion_order = false;
SET memory_limit = '8GB';
SET temp_directory = 'D:/logistics-data/curated/tmp';

ATTACH 'D:/logistics-data/raw/tpcds-sf100.db' AS raw (READ_ONLY);


/* ============================================================
   PROCUREMENT EVENT FLOW v2

   Purpose
   - Convert canonical Sales / Returns into sparse daily
     product×warehouse inventory events.
   - Map historical item SCD keys to the current logical product.
   - Partition the full event flow into 64 buckets for the
     historical procurement backfill generator.

   Output
   D:/logistics-data/curated/procurement_event_flow_v2/
       bucket=0/...
       ...
       bucket=63/...
   ============================================================ */


COPY (
    WITH current_items AS (
        SELECT
            i_item_sk AS current_item_sk,
            i_item_id
        FROM raw.item
        WHERE i_rec_end_date IS NULL
    ),

    item_scd_map AS (
        SELECT
            hist.i_item_sk AS historical_item_sk,
            cur.current_item_sk
        FROM raw.item hist
        JOIN current_items cur
          ON cur.i_item_id = hist.i_item_id
    ),

    all_events AS (

        /* --------------------------------------------------------
           CATALOG OUT
           -------------------------------------------------------- */
        SELECT
            m.current_item_sk,
            s.cs_warehouse_sk AS warehouse_sk,
            s.cs_ship_date_sk AS event_date_sk,
            CAST(SUM(CAST(s.cs_quantity AS BIGINT)) AS BIGINT)
                AS outbound_qty,
            CAST(0 AS BIGINT)
                AS return_qty
        FROM canonical_catalog_sales s
        JOIN item_scd_map m
          ON m.historical_item_sk = s.cs_item_sk
        GROUP BY
            m.current_item_sk,
            s.cs_warehouse_sk,
            s.cs_ship_date_sk


        UNION ALL


        /* --------------------------------------------------------
           WEB OUT
           -------------------------------------------------------- */
        SELECT
            m.current_item_sk,
            s.ws_warehouse_sk AS warehouse_sk,
            s.ws_ship_date_sk AS event_date_sk,
            CAST(SUM(CAST(s.ws_quantity AS BIGINT)) AS BIGINT)
                AS outbound_qty,
            CAST(0 AS BIGINT)
                AS return_qty
        FROM canonical_web_sales s
        JOIN item_scd_map m
          ON m.historical_item_sk = s.ws_item_sk
        GROUP BY
            m.current_item_sk,
            s.ws_warehouse_sk,
            s.ws_ship_date_sk


        UNION ALL


        /* --------------------------------------------------------
           CATALOG RETURN_IN

           canonical_catalog_returns.cr_warehouse_sk already
           contains the final corrected/fallback warehouse.
           -------------------------------------------------------- */
        SELECT
            m.current_item_sk,
            r.cr_warehouse_sk AS warehouse_sk,
            r.cr_returned_date_sk AS event_date_sk,
            CAST(0 AS BIGINT)
                AS outbound_qty,
            CAST(SUM(CAST(r.cr_return_quantity AS BIGINT)) AS BIGINT)
                AS return_qty
        FROM canonical_catalog_returns r
        JOIN item_scd_map m
          ON m.historical_item_sk = r.cr_item_sk
        GROUP BY
            m.current_item_sk,
            r.cr_warehouse_sk,
            r.cr_returned_date_sk


        UNION ALL


        /* --------------------------------------------------------
           WEB RETURN_IN

           canonical_web_returns.wr_return_warehouse_sk is the
           frozen business-policy return warehouse.
           -------------------------------------------------------- */
        SELECT
            m.current_item_sk,
            r.wr_return_warehouse_sk AS warehouse_sk,
            r.wr_returned_date_sk AS event_date_sk,
            CAST(0 AS BIGINT)
                AS outbound_qty,
            CAST(SUM(CAST(r.wr_return_quantity AS BIGINT)) AS BIGINT)
                AS return_qty
        FROM canonical_web_returns r
        JOIN item_scd_map m
          ON m.historical_item_sk = r.wr_item_sk
        GROUP BY
            m.current_item_sk,
            r.wr_return_warehouse_sk,
            r.wr_returned_date_sk
    ),

    daily_flow AS (
        SELECT
            current_item_sk,
            warehouse_sk,
            event_date_sk,

            CAST(
                SUM(outbound_qty)
                AS BIGINT
            ) AS outbound_qty,

            CAST(
                SUM(return_qty)
                AS BIGINT
            ) AS return_qty

        FROM all_events

        GROUP BY
            current_item_sk,
            warehouse_sk,
            event_date_sk
    )

    SELECT
        current_item_sk,
        warehouse_sk,
        event_date_sk,
        outbound_qty,
        return_qty,

        CAST(
            current_item_sk % 64
            AS INTEGER
        ) AS bucket

    FROM daily_flow

    ORDER BY
        bucket,
        current_item_sk,
        warehouse_sk,
        event_date_sk

)
TO 'D:/logistics-data/curated/procurement_event_flow_v2'
(
    FORMAT PARQUET,
    PARTITION_BY (bucket),
    COMPRESSION ZSTD
);


/* ============================================================
   VALIDATION

   Final Data Freeze v1 reference:
   event rows             226,838,714
   product×warehouse       1,530,000
   outbound quantity  10,908,679,689
   return quantity       556,252,500
   ============================================================ */

SELECT
    COUNT(*) AS event_rows,

    COUNT(
        DISTINCT (
            current_item_sk,
            warehouse_sk
        )
    ) AS product_warehouse_pairs,

    SUM(outbound_qty) AS total_outbound_qty,
    SUM(return_qty) AS total_return_qty,

    MIN(bucket) AS min_bucket,
    MAX(bucket) AS max_bucket

FROM read_parquet(
    'D:/logistics-data/curated/procurement_event_flow_v2/bucket=*/*.parquet',
    hive_partitioning = true
);
