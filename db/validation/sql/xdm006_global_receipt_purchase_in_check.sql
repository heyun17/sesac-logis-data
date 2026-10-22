-- Data Freeze v1
-- XDM-006 global exact lineage validation
-- Inbound Receipt Line -> PURCHASE_IN Stock Movement
-- IMPORTANT: compares all 64 buckets globally; does NOT assume bucket numbers align.

PRAGMA threads=8;
SET preserve_insertion_order=false;
SET temp_directory='D:/logistics-data/duckdb-temp';

WITH
r AS (
    SELECT
        receipt_line_id,
        receipt_id,
        po_id,
        current_item_sk,
        warehouse_sk,
        receipt_date,
        received_quantity
    FROM read_parquet(
        'D:/logistics-data/curated/inbound_receipt_lines_v2/bucket=*/data_0.parquet',
        hive_partitioning = true
    )
),
m AS (
    SELECT
        reference_id AS receipt_line_id,
        receipt_id,
        po_id,
        current_item_sk,
        warehouse_sk,
        movement_date,
        quantity
    FROM read_parquet(
        'D:/logistics-data/curated/stock_movements_v2/bucket=*/data_0.parquet',
        hive_partitioning = true
    )
    WHERE movement_type = 'PURCHASE_IN'
      AND reference_type = 'INBOUND_RECEIPT_LINE'
      AND source_channel = 'PROCUREMENT'
),
j AS (
    SELECT
        r.receipt_line_id AS r_line_id,
        r.receipt_id AS r_receipt_id,
        r.po_id AS r_po_id,
        r.current_item_sk AS r_item,
        r.warehouse_sk AS r_wh,
        r.receipt_date AS r_date,
        r.received_quantity AS r_qty,

        m.receipt_line_id AS m_line_id,
        m.receipt_id AS m_receipt_id,
        m.po_id AS m_po_id,
        m.current_item_sk AS m_item,
        m.warehouse_sk AS m_wh,
        m.movement_date AS m_date,
        m.quantity AS m_qty
    FROM r
    FULL OUTER JOIN m
      ON r.receipt_line_id = m.receipt_line_id
),
movement_ref_dups AS (
    SELECT COUNT(*) - COUNT(DISTINCT receipt_line_id) AS duplicate_reference_ids
    FROM m
)
SELECT
    SUM(CASE WHEN r_line_id IS NOT NULL THEN 1 ELSE 0 END)::BIGINT
        AS receipt_line_rows,

    SUM(CASE WHEN m_line_id IS NOT NULL THEN 1 ELSE 0 END)::BIGINT
        AS purchase_in_rows,

    SUM(
        CASE
            WHEN r_line_id IS NOT NULL
             AND m_line_id IS NULL
            THEN 1 ELSE 0
        END
    )::BIGINT AS missing_purchase_in,

    SUM(
        CASE
            WHEN r_line_id IS NULL
             AND m_line_id IS NOT NULL
            THEN 1 ELSE 0
        END
    )::BIGINT AS extra_purchase_in,

    SUM(
        CASE
            WHEN r_line_id IS NOT NULL
             AND m_line_id IS NOT NULL
             AND (
                    r_receipt_id IS DISTINCT FROM m_receipt_id
                 OR r_po_id      IS DISTINCT FROM m_po_id
                 OR r_item       IS DISTINCT FROM m_item
                 OR r_wh         IS DISTINCT FROM m_wh
                 OR r_date       IS DISTINCT FROM m_date
                 OR r_qty        IS DISTINCT FROM m_qty
             )
            THEN 1 ELSE 0
        END
    )::BIGINT AS attribute_mismatch,

    (SELECT duplicate_reference_ids FROM movement_ref_dups)::BIGINT
        AS duplicate_movement_reference_ids
FROM j;
