ATTACH 'D:/logistics-data/raw/tpcds-sf100.db' AS raw (READ_ONLY);


/* ============================================================
   CATALOG SALES
   ============================================================ */

CREATE OR REPLACE VIEW canonical_catalog_sales AS
SELECT
    s.* EXCLUDE (
        cs_sold_date_sk,
        cs_ship_date_sk,
        cs_warehouse_sk,
        cs_quantity
    ),

    COALESCE(
        p.sold_date_sk,
        s.cs_sold_date_sk
    ) AS cs_sold_date_sk,

    COALESCE(
        p.ship_date_sk,
        s.cs_ship_date_sk
    ) AS cs_ship_date_sk,

    COALESCE(
        p.warehouse_sk,
        s.cs_warehouse_sk
    ) AS cs_warehouse_sk,

    COALESCE(
        p.quantity,
        s.cs_quantity
    ) AS cs_quantity,

    COALESCE(
        p.sold_date_source,
        'ORIGINAL'
    ) AS cs_sold_date_source,

    COALESCE(
        p.ship_date_source,
        'ORIGINAL'
    ) AS cs_ship_date_source,

    COALESCE(
        p.warehouse_source,
        'ORIGINAL'
    ) AS cs_warehouse_source,

    COALESCE(
        p.quantity_source,
        'ORIGINAL'
    ) AS cs_quantity_source

FROM raw.catalog_sales s

LEFT JOIN catalog_outbound_patch p
  ON p.cs_order_number = s.cs_order_number
 AND p.cs_item_sk = s.cs_item_sk;


/* ============================================================
   WEB SALES
   ============================================================ */

CREATE OR REPLACE VIEW canonical_web_sales AS
SELECT
    s.* EXCLUDE (
        ws_sold_date_sk,
        ws_ship_date_sk,
        ws_warehouse_sk,
        ws_quantity
    ),

    COALESCE(
        p.sold_date_sk,
        s.ws_sold_date_sk
    ) AS ws_sold_date_sk,

    COALESCE(
        p.ship_date_sk,
        s.ws_ship_date_sk
    ) AS ws_ship_date_sk,

    COALESCE(
        p.warehouse_sk,
        s.ws_warehouse_sk
    ) AS ws_warehouse_sk,

    COALESCE(
        p.quantity,
        s.ws_quantity
    ) AS ws_quantity,

    COALESCE(
        p.sold_date_source,
        'ORIGINAL'
    ) AS ws_sold_date_source,

    COALESCE(
        p.ship_date_source,
        'ORIGINAL'
    ) AS ws_ship_date_source,

    COALESCE(
        p.warehouse_source,
        'ORIGINAL'
    ) AS ws_warehouse_source,

    COALESCE(
        p.quantity_source,
        'ORIGINAL'
    ) AS ws_quantity_source

FROM raw.web_sales s

LEFT JOIN web_outbound_patch p
  ON p.ws_order_number = s.ws_order_number
 AND p.ws_item_sk = s.ws_item_sk;


/* ============================================================
   CATALOG RETURNS
   ============================================================ */

CREATE OR REPLACE VIEW canonical_catalog_returns AS
SELECT
    r.* EXCLUDE (
        cr_return_quantity,
        cr_warehouse_sk
    ),

    COALESCE(
        p.return_quantity,
        r.cr_return_quantity
    ) AS cr_return_quantity,

    COALESCE(
        p.return_warehouse_sk,
        r.cr_warehouse_sk
    ) AS cr_warehouse_sk,

    COALESCE(
        p.return_quantity_source,
        'ORIGINAL'
    ) AS cr_return_quantity_source,

    COALESCE(
        p.return_warehouse_source,
        'ORIGINAL'
    ) AS cr_warehouse_source,

    'ORIGINAL' AS cr_return_date_source

FROM raw.catalog_returns r

LEFT JOIN catalog_returns_patch p
  ON p.cr_order_number = r.cr_order_number
 AND p.cr_item_sk = r.cr_item_sk;


/* ============================================================
   WEB RETURNS
   ============================================================ */

CREATE OR REPLACE VIEW canonical_web_returns AS
SELECT
    r.* EXCLUDE (
        wr_returned_date_sk,
        wr_return_quantity
    ),

    COALESCE(
        p.return_date_sk,
        r.wr_returned_date_sk
    ) AS wr_returned_date_sk,

    COALESCE(
        p.return_quantity,
        r.wr_return_quantity
    ) AS wr_return_quantity,

    s.ws_warehouse_sk
        AS wr_return_warehouse_sk,

    COALESCE(
        p.return_date_source,
        'ORIGINAL'
    ) AS wr_return_date_source,

    COALESCE(
        p.return_quantity_source,
        'ORIGINAL'
    ) AS wr_return_quantity_source,

    'BUSINESS_POLICY'
        AS wr_return_warehouse_source

FROM raw.web_returns r

JOIN canonical_web_sales s
  ON s.ws_order_number = r.wr_order_number
 AND s.ws_item_sk = r.wr_item_sk

LEFT JOIN web_returns_patch p
  ON p.wr_order_number = r.wr_order_number
 AND p.wr_item_sk = r.wr_item_sk;

CHECKPOINT;
