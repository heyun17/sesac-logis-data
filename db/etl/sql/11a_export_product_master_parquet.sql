SET preserve_insertion_order = false;

ATTACH 'D:/logistics-data/curated/logistics-curated.duckdb'
AS curated
(READ_ONLY);


/* ============================================================
   PRODUCT MASTER -> FINAL PARQUET

   Source:
     curated.product_master

   Output:
     final/master/products.parquet

   This file contains the 102,000-product curated master.
   Raw TPC-DS i_product_name must NOT be exported directly.
   ============================================================ */


COPY (
    SELECT
        current_item_sk,
        i_item_id,
        i_product_name,
        i_category,
        i_class,
        i_brand_id,
        i_brand,
        i_manufact_id,
        i_manufact,
        i_current_price,
        i_wholesale_cost

    FROM curated.product_master

    ORDER BY current_item_sk
)
TO 'D:/logistics-data/handoff/data-freeze-v1/final/master/products.parquet'
(
    FORMAT PARQUET,
    COMPRESSION ZSTD
);


/* ============================================================
   VALIDATION
   ============================================================ */

SELECT
    COUNT(*) AS total_products,

    COUNT(DISTINCT current_item_sk)
        AS distinct_item_sk,

    COUNT(DISTINCT i_item_id)
        AS distinct_item_id,

    COUNT(*) FILTER (
        WHERE i_product_name IS NULL
           OR TRIM(i_product_name) = ''
    ) AS missing_product_name,

    COUNT(*) FILTER (
        WHERE i_category IS NULL
           OR TRIM(i_category) = ''
    ) AS missing_category,

    COUNT(*) FILTER (
        WHERE i_class IS NULL
           OR TRIM(i_class) = ''
    ) AS missing_class,

    COUNT(DISTINCT i_product_name)
        AS distinct_product_names

FROM read_parquet(
    'D:/logistics-data/handoff/data-freeze-v1/final/master/products.parquet'
);
