ATTACH 'D:/logistics-data/raw/tpcds-sf100.db' AS raw (READ_ONLY);

SET threads = 8;

-- ============================================================
-- 1. Canonical Catalog Sales
-- ============================================================

COPY (
    SELECT
        *,
        CAST(cs_order_number % 64 AS INTEGER) AS bucket
    FROM canonical_catalog_sales
)
TO 'D:/logistics-data/handoff/data-freeze-v1/final/sales/catalog'
(
    FORMAT PARQUET,
    PARTITION_BY (bucket),
    COMPRESSION ZSTD
);


-- ============================================================
-- 2. Canonical Web Sales
-- ============================================================

COPY (
    SELECT
        *,
        CAST(ws_order_number % 64 AS INTEGER) AS bucket
    FROM canonical_web_sales
)
TO 'D:/logistics-data/handoff/data-freeze-v1/final/sales/web'
(
    FORMAT PARQUET,
    PARTITION_BY (bucket),
    COMPRESSION ZSTD
);


-- ============================================================
-- 3. Canonical Catalog Returns
-- ============================================================

COPY (
    SELECT
        *,
        CAST(cr_order_number % 64 AS INTEGER) AS bucket
    FROM canonical_catalog_returns
)
TO 'D:/logistics-data/handoff/data-freeze-v1/final/returns/catalog'
(
    FORMAT PARQUET,
    PARTITION_BY (bucket),
    COMPRESSION ZSTD
);


-- ============================================================
-- 4. Canonical Web Returns
-- ============================================================

COPY (
    SELECT
        *,
        CAST(wr_order_number % 64 AS INTEGER) AS bucket
    FROM canonical_web_returns
)
TO 'D:/logistics-data/handoff/data-freeze-v1/final/returns/web'
(
    FORMAT PARQUET,
    PARTITION_BY (bucket),
    COMPRESSION ZSTD
);


-- ============================================================
-- 5. Purchase Order Headers
-- ============================================================

COPY (
    SELECT
        *,
        CAST(po_id % 64 AS INTEGER) AS bucket
    FROM purchase_orders_v2
)
TO 'D:/logistics-data/handoff/data-freeze-v1/final/procurement/purchase_orders'
(
    FORMAT PARQUET,
    PARTITION_BY (bucket),
    COMPRESSION ZSTD
);


-- ============================================================
-- 6. Inbound Receipt Headers
-- ============================================================

COPY (
    SELECT
        *,
        CAST(po_id % 64 AS INTEGER) AS bucket
    FROM inbound_receipts_v2
)
TO 'D:/logistics-data/handoff/data-freeze-v1/final/procurement/inbound_receipts'
(
    FORMAT PARQUET,
    PARTITION_BY (bucket),
    COMPRESSION ZSTD
);

DETACH raw;
