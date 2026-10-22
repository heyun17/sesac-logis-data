from pathlib import Path
import csv
import time

import duckdb
import numpy as np
import pyarrow as pa
import pyarrow.parquet as pq
from numba import njit


DB_PATH = Path(r"D:\logistics-data\curated\logistics-curated.duckdb")
FLOW_DIR = Path(r"D:\logistics-data\curated\procurement_event_flow_v2")

LINES_DIR = Path(r"D:\logistics-data\curated\procurement_backfill_lines_v2")
OPENING_DIR = Path(r"D:\logistics-data\curated\opening_inventory_v2")
ENDING_DIR = Path(r"D:\logistics-data\curated\ending_inventory_v2")

TEMP_DIR = Path(r"D:\logistics-data\duckdb-temp")
SUMMARY_PATH = Path(
    r"D:\logistics-data\curated\procurement_backfill_run_summary_v2.csv"
)

BUCKET_COUNT = 64


@njit(cache=True)
def simulate_bucket(
    item_sk,
    warehouse_sk,
    event_day,
    outbound_qty,
    return_qty,
    lead_time_days,
    reorder_point_qty,
    target_stock_qty,
    min_order_qty,
    starts,
    ends,
):
    n_events = len(item_sk)
    n_pairs = len(starts)

    # 한 event date에서 최대 1개의 synthetic receipt만 생성되므로
    # 최대 크기는 event row 수 이하.
    line_item = np.empty(n_events, dtype=np.int64)
    line_warehouse = np.empty(n_events, dtype=np.int64)
    line_po_day = np.empty(n_events, dtype=np.int32)
    line_receipt_day = np.empty(n_events, dtype=np.int32)
    line_qty = np.empty(n_events, dtype=np.int64)

    opening_qty = np.empty(n_pairs, dtype=np.int64)
    ending_qty = np.empty(n_pairs, dtype=np.int64)

    line_count = 0
    po_before_horizon = 0
    negative_inventory = 0
    total_receipt_qty = 0

    min_on_hand = np.int64(9223372036854775807)
    max_on_hand = np.int64(-9223372036854775807)

    for p in range(n_pairs):
        s = starts[p]
        e = ends[p]

        first_day = event_day[s]
        lead = lead_time_days[s]
        reorder = reorder_point_qty[s]
        target = target_stock_qty[s]
        moq = min_order_qty[s]

        # ---------------------------------------------------------
        # Opening Inventory
        #
        # 첫 lead-time 기간 동안에는 PO date가 관측 시작일보다
        # 앞으로 넘어가면 안 되므로 해당 구간의 최대 누적 순수요를
        # opening inventory에 선반영한다.
        #
        # 누적 순수요 = OUT - RETURN
        # ---------------------------------------------------------
        lead_window_end = first_day + lead

        cumulative_net = np.int64(0)
        max_cumulative_net = np.int64(0)

        j = s

        while j < e and event_day[j] < lead_window_end:
            cumulative_net += outbound_qty[j] - return_qty[j]

            if cumulative_net > max_cumulative_net:
                max_cumulative_net = cumulative_net

            j += 1

        opening = target
        opening_candidate = reorder + max_cumulative_net

        if opening_candidate > opening:
            opening = opening_candidate

        opening_qty[p] = opening

        on_hand = opening

        if on_hand < min_on_hand:
            min_on_hand = on_hand

        if on_hand > max_on_hand:
            max_on_hand = on_hand

        # ---------------------------------------------------------
        # Historical reconstruction
        #
        # 같은 날짜 처리 순서:
        #
        # 1. RETURN_IN
        # 2. 필요 시 PURCHASE_IN
        # 3. OUT
        #
        # projected_end = RETURN까지 반영한 뒤
        #                  당일 OUT까지 수행했을 때의 재고
        # ---------------------------------------------------------
        for j in range(s, e):
            projected_end = (
                on_hand
                + return_qty[j]
                - outbound_qty[j]
            )

            if projected_end < reorder:
                gap = target - projected_end

                receipt = (
                    (gap + moq - 1) // moq
                ) * moq

                receipt_day = event_day[j]
                po_day = receipt_day - lead

                line_item[line_count] = item_sk[j]
                line_warehouse[line_count] = warehouse_sk[j]
                line_po_day[line_count] = po_day
                line_receipt_day[line_count] = receipt_day
                line_qty[line_count] = receipt

                line_count += 1
                total_receipt_qty += receipt

                if po_day < first_day:
                    po_before_horizon += 1

                # RETURN + PURCHASE_IN + OUT 반영 완료 상태
                on_hand = projected_end + receipt

            else:
                on_hand = projected_end

            if on_hand < 0:
                negative_inventory += 1

            if on_hand < min_on_hand:
                min_on_hand = on_hand

            if on_hand > max_on_hand:
                max_on_hand = on_hand

        ending_qty[p] = on_hand

    return (
        line_item,
        line_warehouse,
        line_po_day,
        line_receipt_day,
        line_qty,
        line_count,
        opening_qty,
        ending_qty,
        po_before_horizon,
        negative_inventory,
        total_receipt_qty,
        min_on_hand,
        max_on_hand,
    )


def as_numpy(data, name, dtype):
    arr = data[name]

    if np.ma.isMaskedArray(arr):
        if np.any(arr.mask):
            raise RuntimeError(
                f"NULL detected in required column: {name}"
            )

        arr = arr.data

    return np.ascontiguousarray(
        arr,
        dtype=dtype,
    )


def write_lines(
    path,
    item_sk,
    warehouse_sk,
    po_day,
    receipt_day,
    qty,
):
    table = pa.table(
        {
            "current_item_sk": pa.array(
                item_sk,
                type=pa.int64(),
            ),
            "warehouse_sk": pa.array(
                warehouse_sk,
                type=pa.int64(),
            ),
            "po_date": pa.array(
                po_day,
                type=pa.date32(),
            ),
            "receipt_date": pa.array(
                receipt_day,
                type=pa.date32(),
            ),
            "quantity": pa.array(
                qty,
                type=pa.int64(),
            ),
        }
    )

    pq.write_table(
        table,
        path,
        compression="zstd",
        row_group_size=250_000,
    )


def write_inventory(
    path,
    item_sk,
    warehouse_sk,
    event_day,
    qty,
    date_column,
    qty_column,
):
    table = pa.table(
        {
            "current_item_sk": pa.array(
                item_sk,
                type=pa.int64(),
            ),
            "warehouse_sk": pa.array(
                warehouse_sk,
                type=pa.int64(),
            ),
            date_column: pa.array(
                event_day,
                type=pa.date32(),
            ),
            qty_column: pa.array(
                qty,
                type=pa.int64(),
            ),
        }
    )

    pq.write_table(
        table,
        path,
        compression="zstd",
        row_group_size=250_000,
    )


def main():
    start_all = time.perf_counter()

    LINES_DIR.mkdir(
        parents=True,
        exist_ok=True,
    )

    OPENING_DIR.mkdir(
        parents=True,
        exist_ok=True,
    )

    ENDING_DIR.mkdir(
        parents=True,
        exist_ok=True,
    )

    TEMP_DIR.mkdir(
        parents=True,
        exist_ok=True,
    )

    con = duckdb.connect(
        str(DB_PATH),
        read_only=True,
    )

    con.execute("SET threads = 8")
    con.execute("SET memory_limit = '24GB'")
    con.execute(
        f"SET temp_directory = '{TEMP_DIR.as_posix()}'"
    )

    summary = []

    total_lines = 0
    total_receipt_qty = 0
    total_negative = 0
    total_po_before = 0
    total_pairs = 0
    total_events = 0

    for bucket in range(BUCKET_COUNT):
        bucket_start = time.perf_counter()

        input_glob = (
            FLOW_DIR
            / f"bucket={bucket}"
            / "*.parquet"
        )

        line_path = (
            LINES_DIR
            / f"bucket_{bucket:02d}.parquet"
        )

        opening_path = (
            OPENING_DIR
            / f"bucket_{bucket:02d}.parquet"
        )

        ending_path = (
            ENDING_DIR
            / f"bucket_{bucket:02d}.parquet"
        )

        # 중간에 끊겨도 완료된 bucket은 재사용한다.
        if (
            line_path.exists()
            and opening_path.exists()
            and ending_path.exists()
        ):
            print(
                f"[{bucket + 1:02d}/64] "
                f"bucket={bucket:02d} SKIP "
                f"(already completed)",
                flush=True,
            )
            continue

        print(
            f"[{bucket + 1:02d}/64] "
            f"bucket={bucket:02d} loading...",
            flush=True,
        )

        query = f"""
        SELECT
            CAST(f.current_item_sk AS BIGINT)
                AS current_item_sk,

            CAST(f.warehouse_sk AS BIGINT)
                AS warehouse_sk,

            CAST(
                date_diff(
                    'day',
                    DATE '1970-01-01',
                    d.d_date
                )
                AS INTEGER
            ) AS event_day,

            CAST(f.outbound_qty AS BIGINT)
                AS outbound_qty,

            CAST(f.return_qty AS BIGINT)
                AS return_qty,

            CAST(p.lead_time_days AS INTEGER)
                AS lead_time_days,

            CAST(p.reorder_point_qty AS BIGINT)
                AS reorder_point_qty,

            CAST(p.target_stock_qty AS BIGINT)
                AS target_stock_qty,

            CAST(p.min_order_qty AS BIGINT)
                AS min_order_qty

        FROM read_parquet(
            '{input_glob.as_posix()}'
        ) f

        JOIN date_key_map d
          ON d.d_date_sk = f.event_date_sk

        JOIN replenishment_policy p
          ON p.current_item_sk = f.current_item_sk
         AND p.warehouse_sk = f.warehouse_sk

        ORDER BY
            f.current_item_sk,
            f.warehouse_sk,
            d.d_date
        """

        data = con.execute(
            query
        ).fetchnumpy()

        item = as_numpy(
            data,
            "current_item_sk",
            np.int64,
        )

        warehouse = as_numpy(
            data,
            "warehouse_sk",
            np.int64,
        )

        day = as_numpy(
            data,
            "event_day",
            np.int32,
        )

        outbound = as_numpy(
            data,
            "outbound_qty",
            np.int64,
        )

        returned = as_numpy(
            data,
            "return_qty",
            np.int64,
        )

        lead = as_numpy(
            data,
            "lead_time_days",
            np.int32,
        )

        reorder = as_numpy(
            data,
            "reorder_point_qty",
            np.int64,
        )

        target = as_numpy(
            data,
            "target_stock_qty",
            np.int64,
        )

        moq = as_numpy(
            data,
            "min_order_qty",
            np.int64,
        )

        n = len(item)

        if n == 0:
            raise RuntimeError(
                f"bucket {bucket} has no rows"
            )

        change = np.empty(
            n,
            dtype=np.bool_,
        )

        change[0] = True

        change[1:] = (
            (item[1:] != item[:-1])
            |
            (warehouse[1:] != warehouse[:-1])
        )

        starts = np.flatnonzero(
            change
        ).astype(
            np.int64
        )

        ends = np.empty(
            len(starts),
            dtype=np.int64,
        )

        ends[:-1] = starts[1:]
        ends[-1] = n

        (
            line_item,
            line_warehouse,
            line_po_day,
            line_receipt_day,
            line_qty,
            line_count,
            opening_qty,
            ending_qty,
            po_before_horizon,
            negative_inventory,
            bucket_receipt_qty,
            min_on_hand,
            max_on_hand,
        ) = simulate_bucket(
            item,
            warehouse,
            day,
            outbound,
            returned,
            lead,
            reorder,
            target,
            moq,
            starts,
            ends,
        )

        pair_item = item[starts]
        pair_warehouse = warehouse[starts]
        first_day = day[starts]
        last_day = day[ends - 1]

        write_lines(
            line_path,
            line_item[:line_count],
            line_warehouse[:line_count],
            line_po_day[:line_count],
            line_receipt_day[:line_count],
            line_qty[:line_count],
        )

        write_inventory(
            opening_path,
            pair_item,
            pair_warehouse,
            first_day,
            opening_qty,
            "first_event_date",
            "opening_inventory_qty",
        )

        write_inventory(
            ending_path,
            pair_item,
            pair_warehouse,
            last_day,
            ending_qty,
            "last_event_date",
            "ending_inventory_qty",
        )

        elapsed = time.perf_counter() - bucket_start

        pair_count = len(starts)

        total_lines += line_count
        total_receipt_qty += bucket_receipt_qty
        total_negative += negative_inventory
        total_po_before += po_before_horizon
        total_pairs += pair_count
        total_events += n

        summary.append(
            {
                "bucket": bucket,
                "event_rows": n,
                "pairs": pair_count,
                "procurement_lines": line_count,
                "receipt_qty": bucket_receipt_qty,
                "negative_inventory": negative_inventory,
                "po_before_horizon": po_before_horizon,
                "min_on_hand": min_on_hand,
                "max_on_hand": max_on_hand,
                "elapsed_seconds": round(
                    elapsed,
                    3,
                ),
            }
        )

        print(
            f"[{bucket + 1:02d}/64] "
            f"bucket={bucket:02d} DONE | "
            f"events={n:,} | "
            f"pairs={pair_count:,} | "
            f"lines={line_count:,} | "
            f"negative={negative_inventory:,} | "
            f"po_before={po_before_horizon:,} | "
            f"{elapsed:.1f}s",
            flush=True,
        )

        del data
        del item
        del warehouse
        del day
        del outbound
        del returned
        del lead
        del reorder
        del target
        del moq
        del change
        del starts
        del ends

    con.close()

    with SUMMARY_PATH.open(
        "w",
        newline="",
        encoding="utf-8-sig",
    ) as f:
        fields = [
            "bucket",
            "event_rows",
            "pairs",
            "procurement_lines",
            "receipt_qty",
            "negative_inventory",
            "po_before_horizon",
            "min_on_hand",
            "max_on_hand",
            "elapsed_seconds",
        ]

        writer = csv.DictWriter(
            f,
            fieldnames=fields,
        )

        writer.writeheader()
        writer.writerows(summary)

    total_elapsed = (
        time.perf_counter()
        - start_all
    )

    print()
    print(
        "=== FULL PROCUREMENT BACKFILL COMPLETE ==="
    )
    print(
        f"Processed events       : {total_events:,}"
    )
    print(
        f"Product/warehouse pairs: {total_pairs:,}"
    )
    print(
        f"Procurement lines      : {total_lines:,}"
    )
    print(
        f"Total receipt qty      : {total_receipt_qty:,}"
    )
    print(
        f"Negative inventory     : {total_negative:,}"
    )
    print(
        f"PO before horizon      : {total_po_before:,}"
    )
    print(
        f"Elapsed seconds        : {total_elapsed:,.1f}"
    )
    print(
        f"Elapsed minutes        : {total_elapsed / 60:,.1f}"
    )

    if total_negative != 0:
        raise RuntimeError(
            "FAIL: negative inventory detected"
        )

    if total_po_before != 0:
        raise RuntimeError(
            "FAIL: PO before observed horizon detected"
        )

    print()
    print("CORE CHECKS: PASS")


if __name__ == "__main__":
    main()
