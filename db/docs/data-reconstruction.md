# TPC-DS 부족 데이터 보완 및 5년 물류 이력 재구성

## 1. 목적

이 프로젝트는 TPC-DS SF100을 원천 데이터로 사용해 대용량 물류·재고 관리 시스템을 구현한다.

TPC-DS는 판매·반품·상품·창고·재고 스냅샷 등 대규모 데이터를 제공하지만, 실제 물류 시스템에서 필요한 다음 이력이 완전하게 존재하지 않는다.

- 공급사(Supplier) 기준의 조달 관계
- Purchase Order(발주)
- Inbound Receipt(입고)
- `PURCHASE_IN` 재고 이동
- 판매·반품·입고를 하나의 시간축으로 연결하는 Stock Movement Ledger
- 위 Ledger에서 재계산 가능한 운영 재고(Operational Inventory)

따라서 원본 판매·반품 데이터를 새로 만들거나 임의로 변경하는 대신, **TPC-DS의 기존 5년 이력을 최대한 보존하고 부족한 조달·입고 영역만 명시적인 규칙으로 보완**했다.

핵심 원칙은 다음과 같다.

> 원본에서 관측 가능한 값은 보존하고, 원본에 없는 값만 Synthetic/Business Policy로 생성한다.

---

## 2. 왜 TPC-DS 원본만으로는 부족했는가

### 2.1 TPC-DS의 강점

TPC-DS SF100에는 프로젝트에 필요한 대규모 이력이 이미 존재한다.

- Catalog Sales
- Web Sales
- Catalog Returns
- Web Returns
- Item
- Warehouse
- Date Dimension
- Inventory Snapshot

특히 판매·반품 데이터는 수억 건 규모이므로 대용량 ETL, Spark/Hadoop, MySQL Serving DB, 성능 테스트에 사용하기 적합하다.

### 2.2 부족한 부분

TPC-DS에는 고객 주문과 판매 이력은 있지만, 일반적인 물류 시스템의 **공급사 → 발주 → 입고 → 재고증가** 흐름을 직접 재현할 수 있는 조달 데이터가 없다.

또한 TPC-DS의 `inventory`는 주기적인 재고 스냅샷이며, 프로젝트에서 사용하는 판매·반품·입고 Movement를 순차 적용해 만들어진 운영 Ledger가 아니다.

따라서 다음과 같이 구분했다.

```text
TPC-DS inventory
→ 원본 참고 데이터

프로젝트 Operational Inventory
→ Opening Balance
 + RETURN_IN
 + PURCHASE_IN
 - OUT
 을 누적해 재구성한 결과
```

---

## 3. 원본 보존 범위

Warehouse 단위 재고 이력은 창고를 식별할 수 있는 채널만 사용했다.

```text
Catalog Sales / Returns
Web Sales / Returns
```

`store_sales`는 판매 매장 데이터이지만 warehouse key가 존재하지 않으므로 warehouse-level Stock Movement Ledger에서는 제외했다.

판매·반품은 다음 날짜를 사용했다.

| 구분 | Movement 날짜 |
|---|---|
| Catalog Sales | `cs_ship_date_sk` |
| Web Sales | `ws_ship_date_sk` |
| Catalog Returns | `cr_returned_date_sk` |
| Web Returns | `wr_returned_date_sk` |

판매는 주문일이 아니라 **실제 창고 출고일(ship date)** 을 사용했다.

---

## 4. Item SCD 매핑

TPC-DS `item`은 SCD(Slowly Changing Dimension) 구조이므로 동일한 논리 상품이 과거/현재 row로 나뉜다.

검증 결과:

```text
raw.item 전체 row             204,000
논리 상품(i_item_id)          102,000
현재 상품 row                 102,000
현재 상품 중복                     0
```

모든 과거 판매·반품 item key를 다음 방식으로 현재 상품에 연결했다.

```text
과거 item_sk
→ raw.item.i_item_id
→ 동일 i_item_id의 현재 row
→ current_item_sk
```

최종적으로:

```text
102,000 products × 15 warehouses
= 1,530,000 product-warehouse pairs
```

를 기준으로 재고를 관리한다.

---

## 5. Canonical Sales / Returns

원본 Catalog/Web Sales와 Returns는 Canonical View로 정리했다.

Canonical 단계에서는 원본의 NULL 등으로 인해 사용할 수 없는 값을 다음 provenance 기준으로 관리한다.

- `ORIGINAL`
- `EXACT_RECOVERY`
- `DETERMINISTIC_ENRICHMENT`
- `BUSINESS_POLICY`

원본에서 확인 가능한 값은 최대한 그대로 사용하며, 보완한 값은 provenance를 남긴다.

### Catalog Return warehouse 보완

Catalog Return 중 원본 warehouse가 NULL인 행은 287,724건이었다.

전체 Catalog Return의 원본 warehouse는 원래 출고 warehouse와 다를 수 있으므로, 기존 원본 warehouse 값은 수정하지 않았다.

단, 원본 warehouse가 NULL인 287,724건에 대해서는 다음 Business Policy를 적용했다.

```text
원본 return warehouse가 NULL
→ 연결된 Catalog Sales Line의 출고 warehouse 사용
```

provenance:

```text
BUSINESS_POLICY_OUTBOUND_WAREHOUSE_FALLBACK
```

즉 실제 반품 warehouse를 복원했다고 주장하지 않고, 프로젝트 운영 Ledger를 만들기 위한 명시적 fallback 정책으로 관리한다.

---

## 6. Sales / Return Line 식별 및 관계 검증

Catalog/Web Sales와 Returns의 자연키 후보를 검증했다.

```text
(order_number, item_sk)
```

결과:

| Source | Row Count | Duplicate Key |
|---|---:|---:|
| Catalog Sales | 143,997,065 | 0 |
| Web Sales | 72,001,237 | 0 |
| Catalog Returns | 14,399,221 | 0 |
| Web Returns | 7,199,229 | 0 |

Return → Sales 연결도 다음 조건을 검증했다.

```text
Return → Sales 미연결           0
Return quantity > Sale quantity 0
Return date < Ship date          0
```

따라서 최종 Stock Movement에서는 **거래 Line 1건과 Movement 1건을 1:1로 연결**했다.

---

## 7. Procurement Master 생성

TPC-DS에는 공급사 기반 조달 체계가 없으므로 프로젝트용 Procurement Master를 생성했다.

구성 요소:

```text
suppliers
product_suppliers
procurement_cost_basis
lead_time_days
replenishment_policy
```

주요 기준:

- 논리 상품: 102,000개
- Supplier: 1,001개
- Product-Supplier mapping: 102,000건
- Supplier 미확정 fallback 상품: 264개
- Lead Time: 3~10일
- 조달단가:
  - 가능한 경우 TPC-DS item wholesale cost 사용
  - 일부 결측은 관측 가능한 가격 기반 fallback 사용

이 데이터는 TPC-DS 원본 조달 데이터가 아니라 **프로젝트용 Synthetic Procurement Master**이다.

---

## 8. 왜 새로운 5년 데이터를 통째로 만들지 않았는가

전체 5년 이력을 새로 Synthetic 생성하면 기존 TPC-DS의 판매·반품 관계와 대규모 표준 벤치마크의 장점을 버리게 된다.

따라서 다음 방식을 선택했다.

```text
기존 5년 Sales / Returns
→ 그대로 보존

부족한 Procurement / Receipt / Movement
→ 기존 이력과 모순되지 않도록 보완
```

즉 Synthetic 영역을 최소화하고, 원본 데이터의 lineage를 최대한 유지했다.

---

## 9. Historical Procurement Backfill

### 9.1 목적

이 단계의 목적은 미래 수요를 예측하는 재고 최적화가 아니다.

이미 존재하는 5년의 Sales/Returns를 기준으로:

> "이 출고 이력을 실제로 가능하게 하려면 과거에 어떤 발주와 입고가 있었어야 하는가?"

를 역으로 재구성하는 **Historical Reconstruction**이다.

따라서 이 로직은 운영 중 미래 수요를 아는 시스템을 의미하지 않는다.

---

## 10. Opening Inventory 정책

관측 시작 직후 필요한 출고를 처리하기 위해 Opening Inventory를 생성했다.

상품×창고 pair별로 첫 `lead_time` 기간의 최대 누적 순수요를 계산한다.

```text
누적 순수요 = OUT - RETURN_IN
```

Opening Inventory:

```text
max(
    target_stock,
    reorder_point + first lead-time window의 최대 누적 순수요
)
```

목적:

- 관측 시작 이전의 Synthetic PO 생성 방지
- 최초 Lead Time 동안 필요한 판매 이력 보장

검증 결과:

```text
PO before observed horizon = 0
```

---

## 11. 발주·입고 재구성 알고리즘

전체 5년 날짜를 상품×창고별로 매일 순회하면 약 29억 일자 iteration이 필요하므로 사용하지 않았다.

대신 실제 Sales/Return event가 존재하는 날짜만 처리하는 **Sparse Event-Driven 방식**을 사용했다.

같은 날짜의 처리 순서는 다음과 같다.

```text
1. RETURN_IN
2. 필요한 경우 PURCHASE_IN
3. OUT
```

상품×창고별 이벤트 날짜에서:

```text
projected_end
= 현재 on_hand
+ 당일 RETURN_IN
- 당일 OUT
```

`projected_end < reorder_point`이면 Synthetic Receipt를 생성한다.

입고량:

```text
gap = target_stock - projected_end

receipt_qty
= MOQ 단위로 올림한 gap
```

발주일:

```text
PO date = Receipt date - Lead Time
```

즉 입고가 필요했던 시점에서 Lead Time만큼 이전에 발주가 존재했다고 재구성한다.

---

## 12. Full Backfill 결과

v2 기준:

```text
Processed event rows        226,838,714
Product-Warehouse pairs       1,530,000
Procurement Lines           104,694,529
Total Receipt Quantity   10,361,916,018
Negative Inventory                    0
PO Before Horizon                     0
```

전체 generator 실행시간:

```text
87.8 seconds
```

대규모 데이터를 Python 일별 루프로 처리하지 않고, 64개 bucket + Sparse Event 방식으로 처리했다.

---

## 13. Purchase Order 구성

상품별 Procurement Event를 그대로 PO Header로 만들지 않고, 실제 발주 구조처럼 다음 기준으로 Header를 묶었다.

```text
supplier_id
+ warehouse_sk
+ po_date
+ expected_receipt_date
```

그 아래 각 상품을 PO Line으로 연결했다.

최종 v2:

```text
Purchase Order Header    24,045,776
Purchase Order Line     104,694,529
Total Ordered Quantity 10,361,916,018
Invalid Lead Time                    0
```

---

## 14. Inbound Receipt 구성

Historical Backfill에서는 부분입고를 별도로 만들지 않고 PO Line의 수량이 예정 입고일에 전량 입고되는 것으로 구성했다.

따라서:

```text
PO Header      1 : 1 Receipt Header
PO Line        1 : 1 Receipt Line
Receipt Line   1 : 1 PURCHASE_IN Movement
```

최종:

```text
Receipt Header         24,045,776
Receipt Line          104,694,529
PURCHASE_IN Movement  104,694,529
Total PURCHASE_IN  10,361,916,018
```

---

## 15. Line-Level Stock Movement Ledger

초기에는 같은 상품·창고·날짜의 Sales/Returns를 일별 집계 Movement로 구성했으나, 최종 버전에서는 원본 거래 Line까지 직접 추적할 수 있도록 Line-Level Ledger로 변경했다.

최종 관계:

```text
Catalog/Web Sales Line
        ↓ 1:1
OUT Movement

Catalog/Web Return Line
        ↓ 1:1
RETURN_IN Movement

PO Line
        ↓
Receipt Line
        ↓ 1:1
PURCHASE_IN Movement
```

최종 Stock Movement v2:

| Movement | Reference | Rows | Quantity |
|---|---|---:|---:|
| OPENING_BALANCE | OPENING_POLICY | 1,530,000 | 222,248,988 |
| RETURN_IN | CATALOG_RETURN_LINE | 14,399,221 | 370,869,538 |
| RETURN_IN | WEB_RETURN_LINE | 7,199,229 | 185,382,962 |
| PURCHASE_IN | INBOUND_RECEIPT_LINE | 104,694,529 | 10,361,916,018 |
| OUT | CATALOG_SALES_LINE | 143,997,065 | 7,272,215,744 |
| OUT | WEB_SALES_LINE | 72,001,237 | 3,636,463,945 |

전체 Movement:

```text
343,821,281 rows
```

---

## 16. 최종 Inventory 재구성

최종 Inventory는 TPC-DS inventory snapshot을 그대로 사용하는 것이 아니라 Stock Movement Ledger의 누적값으로 계산한다.

```text
Opening Inventory       222,248,988
+ RETURN_IN              556,252,500
+ PURCHASE_IN         10,361,916,018
- OUT                 10,908,679,689
-----------------------------------
Ending Inventory         231,737,817
```

최종 Inventory:

```text
Inventory rows       1,530,000
Negative inventory           0
Minimum inventory           46
Maximum inventory          501
Total inventory      231,737,817
```

Backfill Generator가 계산한 Ending Inventory와 Stock Movement Ledger에서 다시 계산한 Inventory를 1,530,000 pair 전체에 대해 비교했다.

```text
Missing pairs      0
Mismatch pairs     0
Negative pairs     0
```

즉 두 독립 계산 경로의 최종 결과가 완전히 일치한다.

---

## 17. 최종 데이터 연결 구조

```text
Supplier
  │
  ▼
Purchase Order
  │
  ▼
Purchase Order Line
  │
  ▼
Inbound Receipt
  │
  ▼
Inbound Receipt Line
  │
  ▼
PURCHASE_IN Movement
  │
  ├──────────────────────────────┐
  │                              │
  ▼                              │
Stock Movement Ledger            │
  ▲                              │
  │                              │
RETURN_IN Movement ◀─ Return Line│
  ▲                              │
  │                              │
OUT Movement ◀─────── Sales Line │
  │                              │
  └──────────────────────────────┘
                 │
                 ▼
             Inventory
```

---

## 18. 주요 검증 결과

최종 v2에서 다음 조건을 확인했다.

```text
Sales natural-key duplicate          0
Return natural-key duplicate         0
Return → Sales unmatched             0
Return quantity > Sale quantity      0
Return before Ship                   0

PO lead-time violation               0
PO before observed horizon           0
PO / Receipt invalid rows            0
PURCHASE_IN invalid rows             0

Product-Warehouse missing pairs      0
Negative Inventory                   0
Generator ↔ Ledger mismatch          0
```

---

## 19. 데이터 해석 시 주의사항

### Original과 Synthetic을 구분한다

이 프로젝트의 5년 이력 전체가 실제 기업 데이터라는 의미는 아니다.

구분은 다음과 같다.

```text
TPC-DS Original / Canonical
- 상품
- 창고
- Catalog/Web 판매
- Catalog/Web 반품
- 날짜
- 고객 등

Synthetic / Business Policy
- Supplier 구조
- Product-Supplier 관계
- Lead Time
- Procurement Policy
- Opening Inventory
- Purchase Order
- Inbound Receipt
- PURCHASE_IN
- 일부 결측 보완값
```

### Historical Reconstruction과 Forecasting은 다르다

PO/Receipt는 이미 존재하는 과거 OUT/RETURN을 충족하도록 역으로 생성했다.

따라서 이 결과는:

```text
"운영 시스템이 미래 판매량을 완벽히 예측했다"
```

는 의미가 아니다.

정확한 표현은:

> 관측된 5년 판매·반품 이력과 모순되지 않도록 부족한 조달·입고 이력을 결정론적으로 재구성했다.

---

## 20. 최종 결론

TPC-DS의 대규모 판매·반품 데이터를 그대로 활용하면서, 원본에 존재하지 않는 공급사·발주·입고·재고 이동 데이터를 최소한의 Synthetic 영역으로 추가했다.

최종 데이터는 다음 조건을 만족한다.

- 5년 Sales/Returns 보존
- Sales/Return Line 단위 lineage
- Supplier → PO → Receipt → PURCHASE_IN 연결
- Lead Time 적용
- Stock Movement Ledger 재구성
- 1,530,000 Product-Warehouse 전체 Inventory 계산
- 음수재고 0
- PO/Receipt 수량 정합성
- Generator와 Ledger 최종재고 완전 일치
- Original / Recovery / Enrichment / Business Policy provenance 구분

따라서 이 데이터셋을 이후 단계의 기준 데이터로 Freeze하고, Parquet/HDFS/Spark 처리 및 MySQL Serving Schema의 원천으로 사용한다.
