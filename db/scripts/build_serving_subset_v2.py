from __future__ import annotations

from pathlib import Path

import duckdb


RAW_DB = Path(r"D:\logistics-data\raw\tpcds-sf100.db")
CURATED_DB = Path(r"D:\logistics-data\curated\logistics-curated.duckdb")

OUTPUT_DIR = Path(r"D:\logistics-data\serving")
OUTPUT_DB = OUTPUT_DIR / "serving-subset-v2.duckdb"

MOVEMENT_GLOB = (
    "D:/logistics-data/curated/"
    "stock_movements_v2/bucket=*/data_*.parquet"
)

PO_LINE_GLOB = (
    "D:/logistics-data/curated/"
    "purchase_order_lines_v2/bucket=*/data_*.parquet"
)

RECEIPT_LINE_GLOB = (
    "D:/logistics-data/curated/"
    "inbound_receipt_lines_v2/bucket=*/data_*.parquet"
)

PRODUCT_LIMIT = 1000
WINDOW_DAYS = 90


def run_step(
    con: duckdb.DuckDBPyConnection,
    number: int,
    total: int,
    label: str,
    sql: str,
) -> None:
    print(f"[{number:02d}/{total:02d}] {label}", flush=True)
    con.execute(sql)


def main() -> None:
    OUTPUT_DIR.mkdir(parents=True, exist_ok=True)

    if OUTPUT_DB.exists():
        OUTPUT_DB.unlink()

    con = duckdb.connect(str(OUTPUT_DB))

    try:
        con.execute("SET threads = 8")
        con.execute("SET memory_limit = '16GB'")
        con.execute(
            "SET temp_directory = "
            "'D:/logistics-data/duckdb-temp'"
        )
        con.execute("SET preserve_insertion_order = false")

        con.execute(
            f"""
            ATTACH '{RAW_DB.as_posix()}'
            AS raw
            (READ_ONLY)
            """
        )

        con.execute(
            f"""
            ATTACH '{CURATED_DB.as_posix()}'
            AS curated
            (READ_ONLY)
            """
        )

        total_steps = 15

        # --------------------------------------------------------
        # 1. 기준 기간 + 상품 1,000개
        # --------------------------------------------------------
        run_step(
            con,
            1,
            total_steps,
            "90일 기준 기간 및 상품 1,000개 선정",
            f"""
            CREATE TEMP TABLE subset_config AS
            SELECT
                MAX(movement_date) AS window_end,
                MAX(movement_date)
                    - INTERVAL {WINDOW_DAYS - 1} DAY
                    AS window_start
            FROM read_parquet(
                '{MOVEMENT_GLOB}',
                hive_partitioning=true
            )
            WHERE movement_type = 'OUT';

            CREATE TEMP TABLE selected_product_keys AS
            WITH activity AS (
                SELECT
                    m.current_item_sk,

                    COUNT(*) AS movement_rows,

                    COUNT(*) FILTER (
                        WHERE m.movement_type = 'OUT'
                    ) AS out_rows,

                    COUNT(*) FILTER (
                        WHERE m.movement_type = 'RETURN_IN'
                    ) AS return_rows,

                    COUNT(*) FILTER (
                        WHERE m.movement_type = 'PURCHASE_IN'
                    ) AS purchase_rows

                FROM read_parquet(
                    '{MOVEMENT_GLOB}',
                    hive_partitioning=true
                ) m

                CROSS JOIN subset_config c

                WHERE m.movement_date
                      BETWEEN c.window_start
                          AND c.window_end

                GROUP BY m.current_item_sk
            ),
            chosen AS (
                SELECT
                    a.*

                FROM activity a

                JOIN raw.item i
                  ON i.i_item_sk = a.current_item_sk
                 AND i.i_rec_end_date IS NULL

                WHERE a.out_rows > 0

                ORDER BY
                    a.movement_rows DESC,
                    a.current_item_sk

                LIMIT {PRODUCT_LIMIT}
            )
            SELECT
                CAST(
                    ROW_NUMBER() OVER (
                        ORDER BY
                            movement_rows DESC,
                            current_item_sk
                    )
                    AS BIGINT
                ) AS product_id,

                *

            FROM chosen;
            """,
        )

        selected_count = con.execute(
            """
            SELECT COUNT(*)
            FROM selected_product_keys
            """
        ).fetchone()[0]

        if selected_count != PRODUCT_LIMIT:
            raise RuntimeError(
                f"상품 선정 실패: {selected_count} "
                f"!= {PRODUCT_LIMIT}"
            )

        # --------------------------------------------------------
        # 2. Product
        # --------------------------------------------------------
        run_step(
            con,
            2,
            total_steps,
            "products",
            """
            CREATE TABLE products AS
            SELECT
                s.product_id,

                pm.current_item_sk
                    AS source_item_sk,

                COALESCE(
                    pm.i_item_id,
                    'ITEMSK-' ||
                    CAST(pm.current_item_sk AS VARCHAR)
                ) AS source_item_id,

                'SKU-' ||
                LPAD(
                    CAST(s.product_id AS VARCHAR),
                    6,
                    '0'
                ) AS sku,

                pm.i_product_name
                    AS name,

                pm.i_category
                    AS category,

                pm.i_class
                    AS product_class,

                CAST(
                    pm.i_current_price
                    AS DECIMAL(18,2)
                ) AS current_price,

                TRUE AS is_active

            FROM selected_product_keys s

            JOIN curated.product_master pm
              ON pm.current_item_sk
                 = s.current_item_sk

            ORDER BY s.product_id;
            """,
        )

        # --------------------------------------------------------
        # 3. Warehouse
        # --------------------------------------------------------
        run_step(
            con,
            3,
            total_steps,
            "warehouses",
            """
            CREATE TABLE warehouses AS
            WITH numbered AS (
                SELECT
                    CAST(
                        ROW_NUMBER() OVER (
                            ORDER BY w_warehouse_sk
                        )
                        AS SMALLINT
                    ) AS warehouse_id,

                    *

                FROM raw.warehouse
            )
            SELECT
                warehouse_id,

                w_warehouse_sk
                    AS source_warehouse_sk,

                w_warehouse_id
                    AS source_warehouse_id,

                'WH-' ||
                LPAD(
                    CAST(warehouse_id AS VARCHAR),
                    3,
                    '0'
                ) AS warehouse_code,

                'Warehouse ' ||
                LPAD(
                    CAST(warehouse_id AS VARCHAR),
                    2,
                    '0'
                ) ||
                ' - ' ||
                COALESCE(w_city, 'Unknown')
                    AS name,

                w_city AS city,
                w_state AS state,
                w_zip AS zip_code,
                w_country AS country,

                TRUE AS is_active

            FROM numbered

            ORDER BY warehouse_id;
            """,
        )

        # --------------------------------------------------------
        # 4. Supplier / Product-Supplier
        # --------------------------------------------------------
        run_step(
            con,
            4,
            total_steps,
            "suppliers / product_suppliers",
            """
            CREATE TABLE product_suppliers AS
            SELECT
                s.product_id,
                ps.supplier_id,

                CAST(
                    pcb.procurement_unit_cost
                    AS DECIMAL(18,2)
                ) AS procurement_unit_cost,

                ps.supplier_assignment_basis,

                pcb.cost_basis_source,

                pcb.fallback_observation_count,

                ps.provenance
                    AS supplier_provenance,

                pcb.provenance
                    AS cost_provenance

            FROM selected_product_keys s

            JOIN curated.product_suppliers ps
              ON ps.i_item_sk = s.current_item_sk

            JOIN curated.procurement_cost_basis pcb
              ON pcb.i_item_sk = s.current_item_sk

            ORDER BY
                s.product_id,
                ps.supplier_id;


            CREATE TABLE suppliers AS
            SELECT DISTINCT
                src.supplier_id,
                src.supplier_code,
                src.supplier_name,
                src.source_manufacturer_id,
                src.provenance

            FROM curated.suppliers src

            JOIN product_suppliers ps
              ON ps.supplier_id = src.supplier_id

            ORDER BY src.supplier_id;
            """,
        )

        # --------------------------------------------------------
        # 5. Inventory
        # --------------------------------------------------------
        run_step(
            con,
            5,
            total_steps,
            "inventory",
            """
            CREATE TABLE inventory AS
            SELECT
                s.product_id,
                w.warehouse_id,
                i.quantity_on_hand

            FROM selected_product_keys s

            JOIN curated.inventory_v2 i
              ON i.current_item_sk
               = s.current_item_sk

            JOIN warehouses w
              ON w.source_warehouse_sk
               = i.warehouse_sk

            ORDER BY
                s.product_id,
                w.warehouse_id;
            """,
        )

        # --------------------------------------------------------
        # 6. Replenishment Policy
        # --------------------------------------------------------
        run_step(
            con,
            6,
            total_steps,
            "replenishment_policies",
            """
            CREATE TABLE replenishment_policies AS
            SELECT
                s.product_id,
                w.warehouse_id,

                p.supplier_id,

                CAST(
                    p.procurement_unit_cost
                    AS DECIMAL(18,2)
                ) AS procurement_unit_cost,

                CAST(
                    p.avg_daily_outbound_qty
                    AS DECIMAL(18,6)
                ) AS avg_daily_outbound_qty,

                p.lead_time_days,
                p.review_period_days,
                p.safety_days,

                CAST(p.safety_stock_qty AS BIGINT)
                    AS safety_stock_qty,

                CAST(p.reorder_point_qty AS BIGINT)
                    AS reorder_point_qty,

                CAST(p.target_stock_qty AS BIGINT)
                    AS target_stock_qty,

                CAST(p.min_order_qty AS BIGINT)
                    AS min_order_qty,

                p.demand_basis,

                'DATA_FREEZE_V1'
                    AS policy_version,

                p.provenance

            FROM selected_product_keys s

            JOIN curated.replenishment_policy p
              ON p.current_item_sk
               = s.current_item_sk

            JOIN warehouses w
              ON w.source_warehouse_sk
               = p.warehouse_sk

            ORDER BY
                s.product_id,
                w.warehouse_id;
            """,
        )

        # --------------------------------------------------------
        # 7. 90일 Movement
        # --------------------------------------------------------
        run_step(
            con,
            7,
            total_steps,
            "90일 stock movement subset",
            f"""
            CREATE TEMP TABLE movement_window AS
            SELECT
                m.* EXCLUDE (bucket)

            FROM read_parquet(
                '{MOVEMENT_GLOB}',
                hive_partitioning=true
            ) m

            JOIN selected_product_keys s
              ON s.current_item_sk
               = m.current_item_sk

            CROSS JOIN subset_config c

            WHERE m.movement_date
                  BETWEEN c.window_start
                      AND c.window_end;
            """,
        )

        # --------------------------------------------------------
        # 8. Sales Evidence -> Sales
        # --------------------------------------------------------
        run_step(
            con,
            8,
            total_steps,
            "sales_orders / sales_order_lines",
            """
            CREATE TEMP TABLE sales_evidence AS
            SELECT DISTINCT
                m.current_item_sk,
                m.source_channel,
                m.source_order_number,
                m.source_item_sk

            FROM movement_window m

            WHERE m.movement_type IN (
                    'OUT',
                    'RETURN_IN'
                )
              AND m.source_channel IN (
                    'CATALOG',
                    'WEB'
                )
              AND m.source_order_number IS NOT NULL
              AND m.source_item_sk IS NOT NULL;


            CREATE TEMP TABLE sales_source AS

            SELECT
                e.source_channel,
                e.source_order_number,
                e.source_item_sk,

                s.product_id,

                w.warehouse_id,

                sold.d_date
                    AS sold_date,

                shipped.d_date
                    AS ship_date,

                cs.cs_quantity
                    AS quantity,

                cs.cs_sold_date_source
                    AS sold_date_provenance,

                cs.cs_ship_date_source
                    AS ship_date_provenance,

                cs.cs_warehouse_source
                    AS warehouse_provenance,

                cs.cs_quantity_source
                    AS quantity_provenance

            FROM sales_evidence e

            JOIN selected_product_keys s
              ON s.current_item_sk
               = e.current_item_sk

            JOIN curated.canonical_catalog_sales cs
              ON e.source_channel = 'CATALOG'
             AND cs.cs_order_number
                 = e.source_order_number
             AND cs.cs_item_sk
                 = e.source_item_sk

            JOIN warehouses w
              ON w.source_warehouse_sk
               = cs.cs_warehouse_sk

            JOIN raw.date_dim sold
              ON sold.d_date_sk
               = cs.cs_sold_date_sk

            JOIN raw.date_dim shipped
              ON shipped.d_date_sk
               = cs.cs_ship_date_sk


            UNION ALL


            SELECT
                e.source_channel,
                e.source_order_number,
                e.source_item_sk,

                s.product_id,

                w.warehouse_id,

                sold.d_date,
                shipped.d_date,

                ws.ws_quantity,

                ws.ws_sold_date_source,
                ws.ws_ship_date_source,
                ws.ws_warehouse_source,
                ws.ws_quantity_source

            FROM sales_evidence e

            JOIN selected_product_keys s
              ON s.current_item_sk
               = e.current_item_sk

            JOIN curated.canonical_web_sales ws
              ON e.source_channel = 'WEB'
             AND ws.ws_order_number
                 = e.source_order_number
             AND ws.ws_item_sk
                 = e.source_item_sk

            JOIN warehouses w
              ON w.source_warehouse_sk
               = ws.ws_warehouse_sk

            JOIN raw.date_dim sold
              ON sold.d_date_sk
               = ws.ws_sold_date_sk

            JOIN raw.date_dim shipped
              ON shipped.d_date_sk
               = ws.ws_ship_date_sk;


            CREATE TABLE sales_orders AS
            SELECT
                CAST(
                    ROW_NUMBER() OVER (
                        ORDER BY
                            source_channel,
                            source_order_number
                    )
                    AS BIGINT
                ) AS sales_order_id,

                source_channel,
                source_order_number

            FROM (
                SELECT DISTINCT
                    source_channel,
                    source_order_number

                FROM sales_source
            ) x

            ORDER BY sales_order_id;


            CREATE TABLE sales_order_lines AS
            SELECT
                CAST(
                    ROW_NUMBER() OVER (
                        ORDER BY
                            o.sales_order_id,
                            s.source_item_sk
                    )
                    AS BIGINT
                ) AS sales_order_line_id,

                o.sales_order_id,

                s.product_id,
                s.warehouse_id,

                s.source_item_sk,

                s.sold_date,
                s.ship_date,

                s.quantity,

                s.sold_date_provenance,
                s.ship_date_provenance,
                s.warehouse_provenance,
                s.quantity_provenance

            FROM sales_source s

            JOIN sales_orders o
              ON o.source_channel
                 = s.source_channel
             AND o.source_order_number
                 = s.source_order_number

            ORDER BY sales_order_line_id;
            """,
        )

        # --------------------------------------------------------
        # 9. Returns
        # --------------------------------------------------------
        run_step(
            con,
            9,
            total_steps,
            "sales_returns",
            """
            CREATE TEMP TABLE return_evidence AS
            SELECT DISTINCT
                current_item_sk,
                source_channel,
                source_order_number,
                source_item_sk

            FROM movement_window

            WHERE movement_type = 'RETURN_IN'
              AND source_channel IN (
                    'CATALOG',
                    'WEB'
                );


            CREATE TEMP TABLE return_source AS

            SELECT
                e.source_channel,
                e.source_order_number,
                e.source_item_sk,

                w.warehouse_id,

                d.d_date
                    AS return_date,

                cr.cr_return_quantity
                    AS return_quantity,

                cr.cr_reason_sk
                    AS source_reason_sk,

                cr.cr_return_date_source
                    AS return_date_provenance,

                cr.cr_warehouse_source
                    AS warehouse_provenance,

                cr.cr_return_quantity_source
                    AS quantity_provenance

            FROM return_evidence e

            JOIN curated.canonical_catalog_returns cr
              ON e.source_channel = 'CATALOG'
             AND cr.cr_order_number
                 = e.source_order_number
             AND cr.cr_item_sk
                 = e.source_item_sk

            JOIN warehouses w
              ON w.source_warehouse_sk
               = cr.cr_warehouse_sk

            JOIN raw.date_dim d
              ON d.d_date_sk
               = cr.cr_returned_date_sk


            UNION ALL


            SELECT
                e.source_channel,
                e.source_order_number,
                e.source_item_sk,

                w.warehouse_id,

                d.d_date,

                wr.wr_return_quantity,

                wr.wr_reason_sk,

                wr.wr_return_date_source,
                wr.wr_return_warehouse_source,
                wr.wr_return_quantity_source

            FROM return_evidence e

            JOIN curated.canonical_web_returns wr
              ON e.source_channel = 'WEB'
             AND wr.wr_order_number
                 = e.source_order_number
             AND wr.wr_item_sk
                 = e.source_item_sk

            JOIN warehouses w
              ON w.source_warehouse_sk
               = wr.wr_return_warehouse_sk

            JOIN raw.date_dim d
              ON d.d_date_sk
               = wr.wr_returned_date_sk;


            CREATE TABLE sales_returns AS
            SELECT
                CAST(
                    ROW_NUMBER() OVER (
                        ORDER BY
                            o.sales_order_id,
                            r.source_item_sk,
                            r.return_date
                    )
                    AS BIGINT
                ) AS sales_return_id,

                l.sales_order_line_id,

                r.warehouse_id,

                r.return_date,
                r.return_quantity,

                r.source_reason_sk,

                CAST(NULL AS VARCHAR)
                    AS return_reason,

                r.return_date_provenance,
                r.warehouse_provenance,
                r.quantity_provenance

            FROM return_source r

            JOIN sales_orders o
              ON o.source_channel
                 = r.source_channel
             AND o.source_order_number
                 = r.source_order_number

            JOIN sales_order_lines l
              ON l.sales_order_id
                 = o.sales_order_id
             AND l.source_item_sk
                 = r.source_item_sk

            ORDER BY sales_return_id;
            """,
        )

        # --------------------------------------------------------
        # 10. Procurement / Receipt evidence
        # --------------------------------------------------------
        run_step(
            con,
            10,
            total_steps,
            "PO / receipt evidence",
            f"""
            CREATE TEMP TABLE purchase_evidence AS
            SELECT DISTINCT
                current_item_sk,
                CAST(reference_id AS BIGINT)
                    AS receipt_line_id

            FROM movement_window

            WHERE movement_type = 'PURCHASE_IN'
              AND reference_type
                  = 'INBOUND_RECEIPT_LINE'
              AND reference_id IS NOT NULL;


            CREATE TEMP TABLE selected_receipt_lines AS
            SELECT
                r.*

            FROM read_parquet(
                '{RECEIPT_LINE_GLOB}',
                hive_partitioning=true
            ) r

            JOIN purchase_evidence e
              ON e.receipt_line_id
                 = r.receipt_line_id;


            CREATE TEMP TABLE selected_po_lines AS
            SELECT
                p.*

            FROM read_parquet(
                '{PO_LINE_GLOB}',
                hive_partitioning=true
            ) p

            JOIN selected_receipt_lines r
              ON r.po_line_id
                 = p.po_line_id;
            """,
        )

        # --------------------------------------------------------
        # 11. Purchase Orders / Lines
        # --------------------------------------------------------
        run_step(
            con,
            11,
            total_steps,
            "purchase_orders / purchase_order_lines",
            """
            CREATE TABLE purchase_order_lines AS
            SELECT
                p.po_line_id,
                p.po_id,

                s.product_id,

                p.expected_receipt_date,
                p.ordered_quantity,

                CAST(
                    p.procurement_unit_cost
                    AS DECIMAL(18,2)
                ) AS procurement_unit_cost,

                CAST(
                    p.line_amount
                    AS DECIMAL(20,2)
                ) AS line_amount,

                'DATA_FREEZE_V1'
                    AS policy_version,

                p.provenance

            FROM selected_po_lines p

            JOIN selected_product_keys s
              ON s.current_item_sk
                 = p.current_item_sk

            ORDER BY p.po_line_id;


            CREATE TABLE purchase_orders AS
            SELECT
                h.po_id,
                h.supplier_id,

                w.warehouse_id,

                h.po_date,

                COUNT(l.po_line_id)
                    AS line_count,

                SUM(l.ordered_quantity)
                    AS total_order_qty,

                CAST(
                    SUM(l.line_amount)
                    AS DECIMAL(20,2)
                ) AS total_order_amount,

                h.po_status
                    AS status,

                h.provenance

            FROM curated.purchase_orders_v2 h

            JOIN purchase_order_lines l
              ON l.po_id = h.po_id

            JOIN warehouses w
              ON w.source_warehouse_sk
                 = h.warehouse_sk

            GROUP BY
                h.po_id,
                h.supplier_id,
                w.warehouse_id,
                h.po_date,
                h.po_status,
                h.provenance

            ORDER BY h.po_id;
            """,
        )

        # --------------------------------------------------------
        # 12. Receipts / Lines
        # --------------------------------------------------------
        run_step(
            con,
            12,
            total_steps,
            "inbound_receipts / inbound_receipt_lines",
            """
            CREATE TABLE inbound_receipt_lines AS
            SELECT
                r.receipt_line_id,
                r.receipt_id,
                r.po_line_id,

                r.received_quantity,

                CAST(
                    r.procurement_unit_cost
                    AS DECIMAL(18,2)
                ) AS procurement_unit_cost,

                CAST(
                    r.line_amount
                    AS DECIMAL(20,2)
                ) AS line_amount,

                r.provenance

            FROM selected_receipt_lines r

            JOIN purchase_order_lines p
              ON p.po_line_id = r.po_line_id

            ORDER BY r.receipt_line_id;


            CREATE TABLE inbound_receipts AS
            SELECT
                h.receipt_id,
                h.po_id,

                h.receipt_date,

                COUNT(l.receipt_line_id)
                    AS line_count,

                SUM(l.received_quantity)
                    AS total_received_qty,

                h.receipt_status
                    AS status,

                h.provenance

            FROM curated.inbound_receipts_v2 h

            JOIN inbound_receipt_lines l
              ON l.receipt_id = h.receipt_id

            GROUP BY
                h.receipt_id,
                h.po_id,
                h.receipt_date,
                h.receipt_status,
                h.provenance

            ORDER BY h.receipt_id;
            """,
        )

        # --------------------------------------------------------
        # 13. Metrics
        # --------------------------------------------------------
        run_step(
            con,
            13,
            total_steps,
            "product_warehouse_metrics",
            f"""
            CREATE TEMP TABLE movement_metrics AS
            SELECT
                current_item_sk,
                warehouse_sk,

                COUNT(*) FILTER (
                    WHERE movement_type = 'OUT'
                ) AS outbound_line_count,

                COALESCE(
                    SUM(quantity) FILTER (
                        WHERE movement_type = 'OUT'
                    ),
                    0
                ) AS total_outbound_qty,

                COUNT(
                    DISTINCT movement_date
                ) FILTER (
                    WHERE movement_type = 'OUT'
                ) AS active_ship_days,

                COALESCE(
                    SUM(quantity) FILTER (
                        WHERE movement_type = 'RETURN_IN'
                    ),
                    0
                ) AS total_return_qty

            FROM movement_window

            GROUP BY
                current_item_sk,
                warehouse_sk;


            CREATE TABLE product_warehouse_metrics AS
            SELECT
                p.product_id,
                w.warehouse_id,

                COALESCE(
                    m.outbound_line_count,
                    0
                ) AS outbound_line_count,

                COALESCE(
                    m.total_outbound_qty,
                    0
                ) AS total_outbound_qty,

                COALESCE(
                    m.active_ship_days,
                    0
                ) AS active_ship_days,

                CAST(
                    COALESCE(
                        m.total_outbound_qty,
                        0
                    ) / {WINDOW_DAYS}.0
                    AS DECIMAL(18,6)
                ) AS avg_daily_outbound_qty,

                COALESCE(
                    m.total_return_qty,
                    0
                ) AS total_return_qty,

                CASE
                    WHEN COALESCE(
                        m.total_outbound_qty,
                        0
                    ) = 0
                        THEN NULL

                    WHEN COALESCE(
                        m.total_return_qty,
                        0
                    )
                    > m.total_outbound_qty
                        THEN NULL

                    ELSE CAST(
                        m.total_return_qty
                        / CAST(
                            m.total_outbound_qty
                            AS DOUBLE
                        )
                        AS DECIMAL(18,6)
                    )
                END AS return_rate,

                CAST(
                    {WINDOW_DAYS}
                    AS BIGINT
                ) AS horizon_days

            FROM selected_product_keys p

            CROSS JOIN warehouses w

            LEFT JOIN movement_metrics m
              ON m.current_item_sk
                 = p.current_item_sk
             AND m.warehouse_sk
                 = w.source_warehouse_sk

            ORDER BY
                p.product_id,
                w.warehouse_id;
            """,
        )

        # --------------------------------------------------------
        # 14. Stock Movements
        # --------------------------------------------------------
        run_step(
            con,
            14,
            total_steps,
            "stock_movements",
            f"""
            CREATE TEMP TABLE opening_movements AS
            SELECT
                m.* EXCLUDE (bucket)

            FROM read_parquet(
                '{MOVEMENT_GLOB}',
                hive_partitioning=true
            ) m

            JOIN selected_product_keys s
              ON s.current_item_sk
                 = m.current_item_sk

            WHERE m.movement_type
                  = 'OPENING_BALANCE';


            CREATE TEMP TABLE movement_subset AS
            SELECT * FROM opening_movements

            UNION ALL

            SELECT * FROM movement_window;


            CREATE TEMP TABLE sales_line_lookup AS
            SELECT
                o.source_channel,
                o.source_order_number,
                l.source_item_sk,
                l.sales_order_line_id

            FROM sales_order_lines l

            JOIN sales_orders o
              ON o.sales_order_id
                 = l.sales_order_id;


            CREATE TEMP TABLE return_lookup AS
            SELECT
                o.source_channel,
                o.source_order_number,
                l.source_item_sk,
                r.sales_return_id

            FROM sales_returns r

            JOIN sales_order_lines l
              ON l.sales_order_line_id
                 = r.sales_order_line_id

            JOIN sales_orders o
              ON o.sales_order_id
                 = l.sales_order_id;


            CREATE TABLE stock_movements AS
            SELECT
                m.movement_id,

                p.product_id,
                w.warehouse_id,

                m.movement_date,
                m.event_order,

                m.movement_type,

                m.quantity,
                m.quantity_delta,

                CAST(NULL AS BIGINT)
                    AS before_quantity,

                CAST(NULL AS BIGINT)
                    AS after_quantity,

                CASE
                    WHEN m.movement_type = 'OUT'
                        THEN sl.sales_order_line_id
                    ELSE NULL
                END AS sales_order_line_id,

                CASE
                    WHEN m.movement_type = 'RETURN_IN'
                        THEN rl.sales_return_id
                    ELSE NULL
                END AS sales_return_id,

                CASE
                    WHEN m.movement_type = 'PURCHASE_IN'
                        THEN irl.receipt_line_id
                    ELSE NULL
                END AS inbound_receipt_line_id,

                m.source_channel,
                m.source_order_number,
                m.source_item_sk,

                m.reference_type,

                CAST(
                    m.reference_id
                    AS VARCHAR
                ) AS reference_id,

                CAST(NULL AS VARCHAR)
                    AS reason,

                m.provenance

            FROM movement_subset m

            JOIN selected_product_keys p
              ON p.current_item_sk
                 = m.current_item_sk

            JOIN warehouses w
              ON w.source_warehouse_sk
                 = m.warehouse_sk

            LEFT JOIN sales_line_lookup sl
              ON m.movement_type = 'OUT'
             AND sl.source_channel
                 = m.source_channel
             AND sl.source_order_number
                 = m.source_order_number
             AND sl.source_item_sk
                 = m.source_item_sk

            LEFT JOIN return_lookup rl
              ON m.movement_type = 'RETURN_IN'
             AND rl.source_channel
                 = m.source_channel
             AND rl.source_order_number
                 = m.source_order_number
             AND rl.source_item_sk
                 = m.source_item_sk

            LEFT JOIN inbound_receipt_lines irl
              ON m.movement_type = 'PURCHASE_IN'
             AND irl.receipt_line_id
                 = m.reference_id

            ORDER BY
                m.movement_date,
                m.event_order,
                m.movement_id;
            """,
        )

        # --------------------------------------------------------
        # 15. Final validation
        # --------------------------------------------------------
        run_step(
            con,
            15,
            total_steps,
            "15-table validation",
            """
            CREATE TEMP TABLE validation_result AS
            SELECT
                (
                    SELECT COUNT(*)
                    FROM stock_movements
                    WHERE movement_type = 'OUT'
                      AND sales_order_line_id IS NULL
                ) AS out_orphans,

                (
                    SELECT COUNT(*)
                    FROM stock_movements
                    WHERE movement_type = 'RETURN_IN'
                      AND sales_return_id IS NULL
                ) AS return_orphans,

                (
                    SELECT COUNT(*)
                    FROM stock_movements
                    WHERE movement_type = 'PURCHASE_IN'
                      AND inbound_receipt_line_id IS NULL
                ) AS purchase_orphans,

                (
                    SELECT COUNT(*)
                    FROM inventory
                    WHERE quantity_on_hand < 0
                ) AS negative_inventory,

                (
                    SELECT COUNT(*)
                    FROM inventory
                ) AS inventory_rows;
            """,
        )

        validation = con.execute(
            """
            SELECT *
            FROM validation_result
            """
        ).fetchone()

        (
            out_orphans,
            return_orphans,
            purchase_orphans,
            negative_inventory,
            inventory_rows,
        ) = validation

        if out_orphans != 0:
            raise RuntimeError(
                f"OUT FK orphan: {out_orphans}"
            )

        if return_orphans != 0:
            raise RuntimeError(
                f"RETURN_IN FK orphan: "
                f"{return_orphans}"
            )

        if purchase_orphans != 0:
            raise RuntimeError(
                f"PURCHASE_IN FK orphan: "
                f"{purchase_orphans}"
            )

        if negative_inventory != 0:
            raise RuntimeError(
                f"negative inventory: "
                f"{negative_inventory}"
            )

        if inventory_rows != PRODUCT_LIMIT * 15:
            raise RuntimeError(
                "inventory row count mismatch: "
                f"{inventory_rows}"
            )

        table_names = [
            "products",
            "warehouses",
            "suppliers",
            "product_suppliers",
            "inventory",
            "replenishment_policies",
            "product_warehouse_metrics",
            "sales_orders",
            "sales_order_lines",
            "sales_returns",
            "purchase_orders",
            "purchase_order_lines",
            "inbound_receipts",
            "inbound_receipt_lines",
            "stock_movements",
        ]

        print()
        print("=" * 72)
        print("SERVING SUBSET V2 - ROW COUNTS")
        print("=" * 72)

        for table in table_names:
            count = con.execute(
                f"SELECT COUNT(*) FROM {table}"
            ).fetchone()[0]

            print(
                f"{table:30} "
                f"{count:>12,}"
            )

        dates = con.execute(
            """
            SELECT
                window_start,
                window_end
            FROM subset_config
            """
        ).fetchone()

        print()
        print(
            f"window                    "
            f"{dates[0]} ~ {dates[1]}"
        )
        print(
            f"OUT FK orphan             "
            f"{out_orphans}"
        )
        print(
            f"RETURN_IN FK orphan       "
            f"{return_orphans}"
        )
        print(
            f"PURCHASE_IN FK orphan     "
            f"{purchase_orphans}"
        )
        print(
            f"negative inventory        "
            f"{negative_inventory}"
        )
        print()
        print(f"OUTPUT: {OUTPUT_DB}")
        print("=" * 72)

    finally:
        con.close()


if __name__ == "__main__":
    main()
