from __future__ import annotations

import argparse
import json
from datetime import datetime
from pathlib import Path

import duckdb


# ============================================================
# 기본 설정
# ============================================================

DEFAULT_SOURCE = Path(r"D:\logistics-data\raw\tpcds-sf100.db")
DEFAULT_OUTPUT = Path(r"D:\logistics-data\team\dev")
DEFAULT_TEMP = Path(r"D:\logistics-data\tmp")

DEFAULT_SAMPLE_SIZE = 100


# ============================================================
# 실행 옵션
# ============================================================

def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "TPC-DS SF100에서 MVP용 상품 샘플과 "
            "재고/판매/반품 관계 데이터를 생성합니다."
        )
    )

    parser.add_argument(
        "--source",
        type=Path,
        default=DEFAULT_SOURCE,
        help="TPC-DS DuckDB 파일 경로",
    )

    parser.add_argument(
        "--output",
        type=Path,
        default=DEFAULT_OUTPUT,
        help="출력 폴더",
    )

    parser.add_argument(
        "--sample-size",
        type=int,
        default=DEFAULT_SAMPLE_SIZE,
        help="샘플 상품 개수",
    )

    return parser.parse_args()


# ============================================================
# DuckDB 연결
# ============================================================

def connect_duckdb(
    source: Path,
    temp_dir: Path,
) -> duckdb.DuckDBPyConnection:

    temp_dir.mkdir(
        parents=True,
        exist_ok=True,
    )

    con = duckdb.connect(":memory:")

    con.execute("SET threads = 4")
    con.execute("SET memory_limit = '8GB'")
    con.execute(
        f"SET temp_directory = '{temp_dir.as_posix()}'"
    )
    con.execute("SET preserve_insertion_order = false")

    source_path = (
        source.resolve()
        .as_posix()
        .replace("'", "''")
    )

    con.execute(
        f"""
        ATTACH '{source_path}'
        AS src
        (READ_ONLY)
        """
    )

    return con


# ============================================================
# 원본 기본 정보
# ============================================================

def get_source_info(
    con: duckdb.DuckDBPyConnection,
) -> tuple[str, int]:

    latest_date = con.execute(
        """
        SELECT MAX(d.d_date)

        FROM src.inventory AS inv

        JOIN src.date_dim AS d
          ON inv.inv_date_sk = d.d_date_sk
        """
    ).fetchone()[0]

    warehouse_count = con.execute(
        """
        SELECT COUNT(*)
        FROM src.warehouse
        """
    ).fetchone()[0]

    if latest_date is None:
        raise RuntimeError(
            "inventory snapshot 날짜를 찾을 수 없습니다."
        )

    if warehouse_count <= 0:
        raise RuntimeError(
            "warehouse 데이터를 찾을 수 없습니다."
        )

    return (
        str(latest_date),
        int(warehouse_count),
    )


# ============================================================
# 최신 Inventory Snapshot
# ============================================================

def build_latest_inventory(
    con: duckdb.DuckDBPyConnection,
    latest_date: str,
) -> None:

    con.execute(
        f"""
        CREATE TEMP TABLE latest_inventory AS

        SELECT
            inv.inv_item_sk,
            inv.inv_warehouse_sk,
            inv.inv_quantity_on_hand

        FROM src.inventory AS inv

        JOIN src.date_dim AS d
          ON inv.inv_date_sk = d.d_date_sk

        WHERE d.d_date = DATE '{latest_date}'
        """
    )


# ============================================================
# MVP 후보 상품
#
# 조건
# ------------------------------------------------------------
# - 현재 유효 상품
# - category / class 존재
# - 판매가 / 원가 존재
# - 판매가 > 0
# - 원가 > 0
# - 판매가 >= 원가
# - 15개 모든 창고에 재고 존재
# - 재고 NULL 없음
# ============================================================

def build_inventory_candidates(
    con: duckdb.DuckDBPyConnection,
    warehouse_count: int,
) -> None:

    con.execute(
        f"""
        CREATE TEMP TABLE inventory_candidates AS

        SELECT
            i.i_item_sk
                AS source_item_sk,

            i.i_item_id
                AS source_item_id,

            i.i_product_name
                AS source_product_name,

            i.i_brand
                AS source_brand,

            i.i_category
                AS category,

            i.i_class
                AS product_class,

            i.i_current_price
                AS current_price,

            i.i_wholesale_cost
                AS wholesale_cost,

            SUM(inv.inv_quantity_on_hand)
                AS total_stock,

            COUNT(
                DISTINCT inv.inv_warehouse_sk
            ) AS warehouse_count

        FROM latest_inventory AS inv

        JOIN src.item AS i
          ON inv.inv_item_sk = i.i_item_sk

        WHERE
            i.i_rec_end_date IS NULL

            AND i.i_item_id IS NOT NULL
            AND i.i_category IS NOT NULL
            AND i.i_class IS NOT NULL

            AND i.i_current_price IS NOT NULL
            AND i.i_wholesale_cost IS NOT NULL

            -- MVP 가격 품질 조건
            AND i.i_current_price > 0
            AND i.i_wholesale_cost > 0
            AND i.i_current_price >= i.i_wholesale_cost

            -- 재고 NULL 제외
            AND inv.inv_quantity_on_hand IS NOT NULL

        GROUP BY
            i.i_item_sk,
            i.i_item_id,
            i.i_product_name,
            i.i_brand,
            i.i_category,
            i.i_class,
            i.i_current_price,
            i.i_wholesale_cost

        HAVING
            COUNT(
                DISTINCT inv.inv_warehouse_sk
            ) = {warehouse_count}
        """
    )


# ============================================================
# 같은 논리 상품의 모든 과거 Item 버전
#
# TPC-DS item은 SCD 구조라 같은 i_item_id가
# 여러 i_item_sk를 가질 수 있다.
# ============================================================

def build_item_version_map(
    con: duckdb.DuckDBPyConnection,
) -> None:

    con.execute(
        """
        CREATE TEMP TABLE candidate_item_versions AS

        SELECT
            i.i_item_sk,
            i.i_item_id
                AS source_item_id

        FROM src.item AS i

        JOIN (
            SELECT DISTINCT
                source_item_id

            FROM inventory_candidates
        ) AS candidate

          ON i.i_item_id
           = candidate.source_item_id
        """
    )


# ============================================================
# Catalog Sales 집계
#
# 최신 Inventory Snapshot 이후의 판매는 제외.
# ============================================================

def build_sales_metrics(
    con: duckdb.DuckDBPyConnection,
    latest_date: str,
) -> None:

    con.execute(
        f"""
        CREATE TEMP TABLE sales_metrics AS

        SELECT
            v.source_item_id,

            COUNT(*)
                AS sales_row_count,

            SUM(
                COALESCE(
                    cs.cs_quantity,
                    0
                )
            ) AS sales_quantity

        FROM src.catalog_sales AS cs

        JOIN candidate_item_versions AS v
          ON cs.cs_item_sk = v.i_item_sk

        JOIN src.date_dim AS d
          ON cs.cs_sold_date_sk = d.d_date_sk

        WHERE
            d.d_date <= DATE '{latest_date}'

        GROUP BY
            v.source_item_id
        """
    )


# ============================================================
# Catalog Returns 집계
#
# 최신 Inventory Snapshot 이후의 반품은 제외.
# ============================================================

def build_return_metrics(
    con: duckdb.DuckDBPyConnection,
    latest_date: str,
) -> None:

    con.execute(
        f"""
        CREATE TEMP TABLE return_metrics AS

        SELECT
            v.source_item_id,

            COUNT(*)
                AS return_row_count,

            SUM(
                COALESCE(
                    cr.cr_return_quantity,
                    0
                )
            ) AS return_quantity

        FROM src.catalog_returns AS cr

        JOIN candidate_item_versions AS v
          ON cr.cr_item_sk = v.i_item_sk

        JOIN src.date_dim AS d
          ON cr.cr_returned_date_sk = d.d_date_sk

        WHERE
            d.d_date <= DATE '{latest_date}'

        GROUP BY
            v.source_item_id
        """
    )


# ============================================================
# 최종 상품 선정
#
# 조건
# ------------------------------------------------------------
# - Inventory 정상
# - 가격 정상
# - Catalog Sales 존재
# - Catalog Returns 존재
# - category/class가 한쪽으로 몰리지 않도록 분산
# ============================================================

def select_products(
    con: duckdb.DuckDBPyConnection,
    sample_size: int,
) -> None:

    con.execute(
        f"""
        CREATE TEMP TABLE selected_products_raw AS

        WITH candidates AS (

            SELECT
                c.*,

                s.sales_row_count,
                s.sales_quantity,

                r.return_row_count,
                r.return_quantity,

                ROW_NUMBER() OVER (
                    PARTITION BY
                        c.category,
                        c.product_class

                    ORDER BY
                        s.sales_quantity DESC,
                        r.return_quantity DESC,
                        c.source_item_id
                ) AS class_rank

            FROM inventory_candidates AS c

            INNER JOIN sales_metrics AS s
              ON c.source_item_id
               = s.source_item_id

            INNER JOIN return_metrics AS r
              ON c.source_item_id
               = r.source_item_id

            WHERE
                s.sales_row_count > 0
                AND r.return_row_count > 0
        ),

        chosen AS (

            SELECT *

            FROM candidates

            ORDER BY
                class_rank,
                category,
                product_class,
                sales_quantity DESC,
                source_item_id

            LIMIT {sample_size}
        )

        SELECT
            ROW_NUMBER() OVER (
                ORDER BY
                    class_rank,
                    category,
                    product_class,
                    sales_quantity DESC,
                    source_item_id
            ) AS product_id,

            *

        FROM chosen
        """
    )

    # 사람이 읽을 수 있는 서비스 상품명 생성
    con.execute(
        """
        CREATE TEMP TABLE selected_products AS

        WITH numbered AS (

            SELECT
                *,

                ROW_NUMBER() OVER (
                    PARTITION BY
                        category,
                        product_class

                    ORDER BY
                        product_id
                ) AS class_sequence

            FROM selected_products_raw
        )

        SELECT
            CAST(product_id AS BIGINT)
                AS product_id,

            'SKU-' ||
            LPAD(
                CAST(product_id AS VARCHAR),
                6,
                '0'
            ) AS sku,

            category ||
            ' ' ||
            REPLACE(
                product_class,
                '/',
                ' '
            ) ||
            ' ' ||
            LPAD(
                CAST(class_sequence AS VARCHAR),
                3,
                '0'
            ) AS name,

            category,
            product_class,

            source_item_id,
            source_item_sk,

            source_product_name,
            source_brand,

            CAST(
                current_price
                AS DECIMAL(10,2)
            ) AS current_price,

            CAST(
                wholesale_cost
                AS DECIMAL(10,2)
            ) AS wholesale_cost,

            CAST(
                total_stock
                AS BIGINT
            ) AS total_stock,

            warehouse_count,

            sales_row_count,
            sales_quantity,

            return_row_count,
            return_quantity,

            CAST(1 AS INTEGER)
                AS is_active

        FROM numbered

        ORDER BY product_id
        """
    )


# ============================================================
# 창고 Master
# ============================================================

def build_warehouses(
    con: duckdb.DuckDBPyConnection,
) -> None:

    con.execute(
        """
        CREATE TEMP TABLE service_warehouses AS

        WITH numbered AS (

            SELECT
                ROW_NUMBER() OVER (
                    ORDER BY w_warehouse_sk
                ) AS warehouse_id,

                *

            FROM src.warehouse
        )

        SELECT
            CAST(
                warehouse_id
                AS SMALLINT
            ) AS warehouse_id,

            'WH-' ||
            LPAD(
                CAST(
                    warehouse_id
                    AS VARCHAR
                ),
                3,
                '0'
            ) AS warehouse_code,

            'Warehouse ' ||
            LPAD(
                CAST(
                    warehouse_id
                    AS VARCHAR
                ),
                2,
                '0'
            ) ||
            ' - ' ||
            COALESCE(
                w_city,
                'Unknown'
            ) ||
            ', ' ||
            COALESCE(
                w_state,
                'NA'
            ) AS name,

            w_city
                AS city,

            w_state
                AS state,

            w_zip
                AS zip_code,

            w_country
                AS country,

            w_warehouse_sk
                AS source_warehouse_sk,

            w_warehouse_id
                AS source_warehouse_id,

            CAST(1 AS INTEGER)
                AS is_active

        FROM numbered

        ORDER BY warehouse_id
        """
    )


# ============================================================
# 현재 재고
# ============================================================

def build_inventory(
    con: duckdb.DuckDBPyConnection,
) -> None:

    con.execute(
        """
        CREATE TEMP TABLE service_inventory AS

        SELECT
            p.product_id,
            w.warehouse_id,

            inv.inv_quantity_on_hand
                AS quantity_on_hand

        FROM latest_inventory AS inv

        JOIN selected_products AS p
          ON inv.inv_item_sk
           = p.source_item_sk

        JOIN service_warehouses AS w
          ON inv.inv_warehouse_sk
           = w.source_warehouse_sk

        ORDER BY
            p.product_id,
            w.warehouse_id
        """
    )


# ============================================================
# 초기 재고 Movement
#
# 실제 입고 기록으로 해석하지 않고,
# TPC-DS snapshot을 서비스 최초 상태로 등록한 기록.
# ============================================================

def build_initial_movements(
    con: duckdb.DuckDBPyConnection,
    latest_date: str,
) -> None:

    con.execute(
        f"""
        CREATE TEMP TABLE service_stock_movements AS

        SELECT
            CAST(
                ROW_NUMBER() OVER (
                    ORDER BY
                        product_id,
                        warehouse_id
                )
                AS BIGINT
            ) AS movement_id,

            product_id,
            warehouse_id,

            'INIT'
                AS movement_type,

            quantity_on_hand
                AS quantity_delta,

            0
                AS before_quantity,

            quantity_on_hand
                AS after_quantity,

            'SOURCE_SNAPSHOT'
                AS reference_type,

            '{latest_date}'
                AS reference_id,

            'Initial stock from TPC-DS inventory snapshot'
                AS reason

        FROM service_inventory

        ORDER BY movement_id
        """
    )


# ============================================================
# CSV 출력
# ============================================================

def export_csv(
    con: duckdb.DuckDBPyConnection,
    query: str,
    path: Path,
) -> None:

    # 이전 결과가 있으면 자동 삭제
    if path.exists():
        path.unlink()

    target = (
        path.resolve()
        .as_posix()
        .replace("'", "''")
    )

    con.execute(
        f"""
        COPY (
            {query}
        )
        TO '{target}'
        (
            FORMAT CSV,
            HEADER TRUE
        )
        """
    )


# ============================================================
# 사람이 보는 상품 카탈로그
# ============================================================

def export_product_catalog(
    con: duckdb.DuckDBPyConnection,
    output: Path,
) -> None:

    sample_size = con.execute(
        """
        SELECT COUNT(*)
        FROM selected_products
        """
    ).fetchone()[0]

    # 이전 실행에서 생성된 상품 카탈로그 삭제
    for old_catalog in output.glob(
        "product_catalog_*.csv"
    ):
        old_catalog.unlink()

    export_csv(
        con,
        """
        SELECT
            product_id,
            sku,
            name,

            category,
            product_class,

            current_price,
            wholesale_cost,

            total_stock,
            warehouse_count,

            sales_row_count,
            sales_quantity,

            return_row_count,
            return_quantity,

            source_item_id,
            source_product_name,
            source_brand

        FROM selected_products

        ORDER BY product_id
        """,
        output / f"product_catalog_{sample_size}.csv",
    )


# ============================================================
# DB 적재용 CSV
# ============================================================

def export_database_csvs(
    con: duckdb.DuckDBPyConnection,
    output: Path,
) -> None:

    export_csv(
        con,
        """
        SELECT
            product_id,
            sku,
            name,
            category,
            product_class,
            source_item_id,
            current_price,
            wholesale_cost,
            is_active

        FROM selected_products

        ORDER BY product_id
        """,
        output / "products.csv",
    )

    export_csv(
        con,
        """
        SELECT
            warehouse_id,
            warehouse_code,
            name,
            city,
            state,
            zip_code,
            country,
            source_warehouse_sk,
            source_warehouse_id,
            is_active

        FROM service_warehouses

        ORDER BY warehouse_id
        """,
        output / "warehouses.csv",
    )

    export_csv(
        con,
        """
        SELECT
            product_id,
            warehouse_id,
            quantity_on_hand

        FROM service_inventory

        ORDER BY
            product_id,
            warehouse_id
        """,
        output / "inventory.csv",
    )

    export_csv(
        con,
        """
        SELECT
            movement_id,
            product_id,
            warehouse_id,
            movement_type,
            quantity_delta,
            before_quantity,
            after_quantity,
            reference_type,
            reference_id,
            reason

        FROM service_stock_movements

        ORDER BY movement_id
        """,
        output / "stock_movements.csv",
    )


# ============================================================
# MySQL Core Schema v1
# ============================================================

def write_schema(
    output: Path,
) -> None:

    schema = """
CREATE TABLE products (
    product_id BIGINT AUTO_INCREMENT PRIMARY KEY,

    sku VARCHAR(32)
        NOT NULL UNIQUE,

    name VARCHAR(150)
        NOT NULL,

    category VARCHAR(50),

    product_class VARCHAR(80),

    source_item_id VARCHAR(32)
        NOT NULL UNIQUE,

    current_price DECIMAL(10,2),

    wholesale_cost DECIMAL(10,2),

    is_active BOOLEAN
        NOT NULL DEFAULT TRUE,

    created_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP,

    updated_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP
        ON UPDATE CURRENT_TIMESTAMP
);


CREATE TABLE warehouses (
    warehouse_id SMALLINT PRIMARY KEY,

    warehouse_code VARCHAR(20)
        NOT NULL UNIQUE,

    name VARCHAR(120)
        NOT NULL,

    city VARCHAR(100),

    state CHAR(2),

    zip_code VARCHAR(20),

    country VARCHAR(100),

    source_warehouse_sk BIGINT
        NOT NULL UNIQUE,

    source_warehouse_id VARCHAR(32)
        NOT NULL UNIQUE,

    is_active BOOLEAN
        NOT NULL DEFAULT TRUE,

    created_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP,

    updated_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP
        ON UPDATE CURRENT_TIMESTAMP
);


CREATE TABLE inventory (
    product_id BIGINT
        NOT NULL,

    warehouse_id SMALLINT
        NOT NULL,

    quantity_on_hand INT
        NOT NULL,

    updated_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP
        ON UPDATE CURRENT_TIMESTAMP,

    PRIMARY KEY (
        product_id,
        warehouse_id
    ),

    CONSTRAINT fk_inventory_product
        FOREIGN KEY (product_id)
        REFERENCES products(product_id),

    CONSTRAINT fk_inventory_warehouse
        FOREIGN KEY (warehouse_id)
        REFERENCES warehouses(warehouse_id),

    CONSTRAINT chk_inventory_nonnegative
        CHECK (quantity_on_hand >= 0)
);


CREATE TABLE stock_movements (
    movement_id BIGINT AUTO_INCREMENT PRIMARY KEY,

    product_id BIGINT
        NOT NULL,

    warehouse_id SMALLINT
        NOT NULL,

    movement_type VARCHAR(30)
        NOT NULL,

    quantity_delta INT
        NOT NULL,

    before_quantity INT,

    after_quantity INT
        NOT NULL,

    reference_type VARCHAR(30),

    reference_id VARCHAR(64),

    reason VARCHAR(255),

    created_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT fk_movement_product
        FOREIGN KEY (product_id)
        REFERENCES products(product_id),

    CONSTRAINT fk_movement_warehouse
        FOREIGN KEY (warehouse_id)
        REFERENCES warehouses(warehouse_id),

    CONSTRAINT chk_movement_after_nonnegative
        CHECK (after_quantity >= 0)
);


CREATE INDEX idx_inventory_warehouse
    ON inventory(warehouse_id);


CREATE INDEX idx_stock_movements_product
    ON stock_movements(product_id);


CREATE INDEX idx_stock_movements_warehouse
    ON stock_movements(warehouse_id);


CREATE INDEX idx_stock_movements_created_at
    ON stock_movements(created_at);
""".strip()

    (output / "schema.sql").write_text(
        schema + "\n",
        encoding="utf-8",
    )


# ============================================================
# 최종 검증
# ============================================================

def validate(
    con: duckdb.DuckDBPyConnection,
    sample_size: int,
    warehouse_count: int,
) -> dict:

    products = con.execute(
        """
        SELECT COUNT(*)
        FROM selected_products
        """
    ).fetchone()[0]

    warehouses = con.execute(
        """
        SELECT COUNT(*)
        FROM service_warehouses
        """
    ).fetchone()[0]

    inventory = con.execute(
        """
        SELECT COUNT(*)
        FROM service_inventory
        """
    ).fetchone()[0]

    movements = con.execute(
        """
        SELECT COUNT(*)
        FROM service_stock_movements
        """
    ).fetchone()[0]

    null_stock = con.execute(
        """
        SELECT COUNT(*)

        FROM service_inventory

        WHERE quantity_on_hand IS NULL
        """
    ).fetchone()[0]

    negative_stock = con.execute(
        """
        SELECT COUNT(*)

        FROM service_inventory

        WHERE quantity_on_hand < 0
        """
    ).fetchone()[0]

    duplicate_inventory = con.execute(
        """
        SELECT COUNT(*)

        FROM (
            SELECT
                product_id,
                warehouse_id,
                COUNT(*) AS cnt

            FROM service_inventory

            GROUP BY
                product_id,
                warehouse_id

            HAVING COUNT(*) > 1
        )
        """
    ).fetchone()[0]

    products_without_sales = con.execute(
        """
        SELECT COUNT(*)

        FROM selected_products

        WHERE sales_row_count <= 0
        """
    ).fetchone()[0]

    products_without_returns = con.execute(
        """
        SELECT COUNT(*)

        FROM selected_products

        WHERE return_row_count <= 0
        """
    ).fetchone()[0]

    products_below_cost = con.execute(
        """
        SELECT COUNT(*)

        FROM selected_products

        WHERE current_price < wholesale_cost
        """
    ).fetchone()[0]

    invalid_price = con.execute(
        """
        SELECT COUNT(*)

        FROM selected_products

        WHERE current_price <= 0
           OR wholesale_cost <= 0
        """
    ).fetchone()[0]

    null_price = con.execute(
        """
        SELECT COUNT(*)

        FROM selected_products

        WHERE current_price IS NULL
           OR wholesale_cost IS NULL
        """
    ).fetchone()[0]

    category_count = con.execute(
        """
        SELECT COUNT(
            DISTINCT category
        )

        FROM selected_products
        """
    ).fetchone()[0]

    class_count = con.execute(
        """
        SELECT COUNT(
            DISTINCT
            category || '|' || product_class
        )

        FROM selected_products
        """
    ).fetchone()[0]

    stock_stats = con.execute(
        """
        SELECT
            MIN(quantity_on_hand),
            MAX(quantity_on_hand),
            AVG(quantity_on_hand)

        FROM service_inventory
        """
    ).fetchone()

    expected_inventory = (
        sample_size * warehouse_count
    )

    result = {
        "products":
            int(products),

        "warehouses":
            int(warehouses),

        "inventory":
            int(inventory),

        "stock_movements":
            int(movements),

        "expected_inventory":
            int(expected_inventory),

        "null_stock":
            int(null_stock),

        "negative_stock":
            int(negative_stock),

        "duplicate_inventory_keys":
            int(duplicate_inventory),

        "products_without_sales":
            int(products_without_sales),

        "products_without_returns":
            int(products_without_returns),

        "products_below_cost":
            int(products_below_cost),

        "invalid_price":
            int(invalid_price),

        "null_price":
            int(null_price),

        "distinct_categories":
            int(category_count),

        "distinct_category_classes":
            int(class_count),

        "min_stock":
            int(stock_stats[0]),

        "max_stock":
            int(stock_stats[1]),

        "avg_stock":
            round(
                float(stock_stats[2]),
                2,
            ),
    }

    if products != sample_size:
        raise RuntimeError(
            f"상품 수 오류: "
            f"{products} != {sample_size}"
        )

    if warehouses != warehouse_count:
        raise RuntimeError(
            f"창고 수 오류: "
            f"{warehouses} != {warehouse_count}"
        )

    if inventory != expected_inventory:
        raise RuntimeError(
            f"inventory 행 수 오류: "
            f"{inventory} != {expected_inventory}"
        )

    if movements != expected_inventory:
        raise RuntimeError(
            f"stock_movements 행 수 오류: "
            f"{movements} != {expected_inventory}"
        )

    if null_stock != 0:
        raise RuntimeError(
            f"NULL 재고 발견: {null_stock}"
        )

    if negative_stock != 0:
        raise RuntimeError(
            f"음수 재고 발견: {negative_stock}"
        )

    if duplicate_inventory != 0:
        raise RuntimeError(
            f"inventory PK 중복 발견: "
            f"{duplicate_inventory}"
        )

    if products_without_sales != 0:
        raise RuntimeError(
            f"판매 이력 없는 상품 발견: "
            f"{products_without_sales}"
        )

    if products_without_returns != 0:
        raise RuntimeError(
            f"반품 이력 없는 상품 발견: "
            f"{products_without_returns}"
        )

    if products_below_cost != 0:
        raise RuntimeError(
            f"판매가 < 원가 상품 발견: "
            f"{products_below_cost}"
        )

    if invalid_price != 0:
        raise RuntimeError(
            f"0 이하 가격 상품 발견: "
            f"{invalid_price}"
        )

    if null_price != 0:
        raise RuntimeError(
            f"NULL 가격 상품 발견: "
            f"{null_price}"
        )

    return result


# ============================================================
# Manifest
# ============================================================

def write_manifest(
    output: Path,
    source: Path,
    snapshot_date: str,
    sample_size: int,
    validation: dict,
) -> None:

    manifest = {
        "generated_at": datetime.now().isoformat(
            timespec="seconds"
        ),

        "source": {
            "dataset": "TPC-DS SF100",
            "database": source.name,
            "inventory_snapshot_date":
                snapshot_date,
        },

        "sample": {
            "purpose":
                "MVP team development sample",

            "product_count":
                sample_size,

            "selection_rule": [
                "current item version",
                "category exists",
                "class exists",
                "current price exists",
                "wholesale cost exists",
                "current price > 0",
                "wholesale cost > 0",
                (
                    "current price >= "
                    "wholesale cost"
                ),
                (
                    "non-null inventory "
                    "in every warehouse"
                ),
                (
                    "catalog sales history "
                    "exists"
                ),
                (
                    "catalog return history "
                    "exists"
                ),
                (
                    "sales and returns are "
                    "restricted to inventory "
                    "snapshot date or earlier"
                ),
                (
                    "category/class diversity "
                    "using class-ranked selection"
                ),
            ],
        },

        "validation":
            validation,
    }

    with (
        output / "manifest.json"
    ).open(
        "w",
        encoding="utf-8",
    ) as f:

        json.dump(
            manifest,
            f,
            ensure_ascii=False,
            indent=2,
        )


# ============================================================
# Main
# ============================================================

def main() -> None:
    args = parse_args()

    source: Path = args.source
    output: Path = args.output
    sample_size: int = args.sample_size

    if not source.exists():
        raise FileNotFoundError(
            f"원본 DB가 없습니다:\n{source}"
        )

    if sample_size <= 0:
        raise ValueError(
            "sample-size는 1 이상이어야 합니다."
        )

    output.mkdir(
        parents=True,
        exist_ok=True,
    )

    print()
    print("=" * 60)
    print("TPC-DS MVP TEAM SAMPLE BUILDER")
    print("=" * 60)

    con = connect_duckdb(
        source,
        DEFAULT_TEMP,
    )

    try:
        print("[1/11] 원본 정보 확인")

        latest_date, warehouse_count = (
            get_source_info(con)
        )

        print(
            f"       snapshot  : {latest_date}"
        )

        print(
            f"       warehouses: {warehouse_count}"
        )

        print(
            "[2/11] 최신 inventory snapshot 생성"
        )

        build_latest_inventory(
            con,
            latest_date,
        )

        print(
            "[3/11] MVP 상품 후보 생성 "
            "(판매가 >= 원가 포함)"
        )

        build_inventory_candidates(
            con,
            warehouse_count,
        )

        print(
            "[4/11] 상품 버전 관계 생성"
        )

        build_item_version_map(con)

        print(
            "[5/11] catalog_sales 이력 집계"
        )

        build_sales_metrics(
            con,
            latest_date,
        )

        print(
            "[6/11] catalog_returns 이력 집계"
        )

        build_return_metrics(
            con,
            latest_date,
        )

        print(
            "[7/11] 최종 상품 샘플 선정"
        )

        select_products(
            con,
            sample_size,
        )

        print(
            "[8/11] 창고 / 현재재고 / INIT 생성"
        )

        build_warehouses(con)

        build_inventory(con)

        build_initial_movements(
            con,
            latest_date,
        )

        print(
            "[9/11] 데이터 품질 검증"
        )

        validation = validate(
            con,
            sample_size,
            warehouse_count,
        )

        print(
            "[10/11] CSV / schema / manifest 출력"
        )

        export_product_catalog(
            con,
            output,
        )

        export_database_csvs(
            con,
            output,
        )

        write_schema(output)

        write_manifest(
            output,
            source,
            latest_date,
            sample_size,
            validation,
        )

        print(
            "[11/11] 완료"
        )

        print()
        print("=" * 60)
        print("BUILD SUCCESS")
        print("=" * 60)

        print(
            f"products          : "
            f"{validation['products']}"
        )

        print(
            f"warehouses        : "
            f"{validation['warehouses']}"
        )

        print(
            f"inventory         : "
            f"{validation['inventory']}"
        )

        print(
            f"stock_movements   : "
            f"{validation['stock_movements']}"
        )

        print(
            f"categories        : "
            f"{validation['distinct_categories']}"
        )

        print(
            f"category/classes  : "
            f"{validation['distinct_category_classes']}"
        )

        print(
            f"missing sales     : "
            f"{validation['products_without_sales']}"
        )

        print(
            f"missing returns   : "
            f"{validation['products_without_returns']}"
        )

        print(
            f"price below cost  : "
            f"{validation['products_below_cost']}"
        )

        print(
            f"invalid price     : "
            f"{validation['invalid_price']}"
        )

        print(
            f"NULL price        : "
            f"{validation['null_price']}"
        )

        print(
            f"NULL stock        : "
            f"{validation['null_stock']}"
        )

        print(
            f"negative stock    : "
            f"{validation['negative_stock']}"
        )

        print(
            f"stock range       : "
            f"{validation['min_stock']} "
            f"~ "
            f"{validation['max_stock']}"
        )

        print()
        print(
            f"OUTPUT: {output.resolve()}"
        )
        print()

    finally:
        con.close()


if __name__ == "__main__":
    main()