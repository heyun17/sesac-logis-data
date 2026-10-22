# Data Freeze v1 Validation

Data Freeze v1 생성 결과의 정합성, 계보(Lineage), 재고 원장, 발주·입고 재구성 정책을 검증하기 위한 DuckDB 기반 검증 코드다.

이 디렉터리는 과거의 작업 Registry가 아니라 **최종적으로 구현된 검증 자산만 보존**한다.

---

## 1. 검증 대상

주요 검증 범위:

- Opening Inventory
- Replenishment Policy
- Purchase Orders
- Inbound Receipts
- Stock Movements
- Inventory Ledger
- Sales / Returns → Stock Movement Lineage
- Receipt → PURCHASE_IN Lineage
- Historical Reconstruction Policy Replay
- Provenance
- Temporal Causality

대상 데이터는 주로 다음 위치의 로컬 DuckDB / Parquet를 사용한다.

```text
D:\logistics-data\raw\tpcds-sf100.db
D:\logistics-data\curated\logistics-curated.duckdb
D:\logistics-data\curated\...
```

대용량 검증이므로 일부 SQL은 수억 건 Parquet를 직접 스캔한다.

---

## 2. 최종 Data Freeze 기준

최종 Data Freeze v1:

```text
Datasets       17
Parquet files  585
Total bytes    23,655,320,752

Products       102,000
Warehouses     15
Inventory      1,530,000

Stock Movements        343,821,281
Purchase Orders         24,045,776
Purchase Order Lines   104,694,529
Inbound Receipts        24,045,776
Inbound Receipt Lines  104,694,529
```

Stock Movement 구성:

| movement_type | rows |
|---|---:|
| OPENING_BALANCE | 1,530,000 |
| OUT | 215,998,302 |
| RETURN_IN | 21,598,450 |
| PURCHASE_IN | 104,694,529 |
| **Total** | **343,821,281** |

최종 확인된 핵심 무결성:

```text
Negative inventory rows               0
Generator ↔ Ledger inventory mismatch 0
Ending inventory total quantity       231,737,817
```

전달본 파일 검증:

```text
Source files  585
Copied files  585
SHA-256 match 585 / 585
```

---

## 3. 검증 파일 구조

```text
validation/
├─ README.md
├─ canonical_view_definitions.csv
├─ provenance_etl_logic.txt
├─ run_historical_reconstruction_deep_check_all.py
├─ run_remaining_freeze_lineage_inventory_checks.py
└─ sql/
   ├─ historical_reconstruction_deep_check_bucket0.sql
   ├─ inventory_ledger.sql
   ├─ movements.sql
   ├─ opening_inventory.sql
   ├─ provenance.sql
   ├─ provenance_deep.sql
   ├─ purchase_orders.sql
   ├─ receipts.sql
   ├─ replenishment.sql
   ├─ temporal.sql
   └─ xdm006_global_receipt_purchase_in_check.sql
```

---

## 4. 기본 Domain 검증

### `sql/opening_inventory.sql`

OPENING_BALANCE 검증:

- 전체 행 수
- 상품×창고 중복
- NULL 수량
- 음수 수량
- provenance 누락

---

### `sql/replenishment.sql`

Replenishment Policy 검증:

- 상품×창고 중복
- Safety Stock
- Reorder Point
- Target Stock
- MOQ
- Lead Time
- Review Period
- Safety Days
- 정책 공식 재계산
- provenance

Data Freeze v1에서 사용한 주요 정책 공식도 다시 계산하여 검증한다.

---

### `sql/purchase_orders.sql`

발주 및 발주 Line 검증:

- 수량
- 단가
- Product / Supplier / Warehouse 관계
- Product-Supplier 관계
- MOQ
- provenance
- Header / Line 관계

심층적인 발주 발생 조건과 발주량 재계산은 별도 Historical Reconstruction Replay에서 검증한다.

---

### `sql/receipts.sql`

입고 검증:

- Receipt ↔ PO 관계
- Receipt Line ↔ PO Line 관계
- 상품
- 창고
- 공급사
- 입고 수량
- 과입고
- PO / Receipt 시간 순서
- Lead Time
- Header 합계
- Line 식별자 관계

---

### `sql/movements.sql`

343,821,281건 Stock Movement에 대해 다음을 검증한다.

- 허용 Movement Type
- Movement Type별 `quantity_delta` 방향
- OUT 근거 정보
- RETURN_IN 근거 정보
- PURCHASE_IN 근거 정보
- OPENING_BALANCE
- Product / Warehouse 관계
- provenance
- 필수 식별 정보

Movement 전체 ID에 대한 별도의 글로벌 `DISTINCT` 검사는 추가적인 343.8M행 전체 DISTINCT 비용 때문에 최종 검증 세트에서는 생략했다.

---

## 5. Inventory Ledger 검증

### `sql/inventory_ledger.sql`

Stock Movement 전체를 상품×창고 단위로 집계하여 최종 Inventory와 비교한다.

주요 검증:

```text
Canonical Sales qty
        ↕
OUT Movement qty

Canonical Returns qty
        ↕
RETURN_IN Movement qty

Inbound Receipt qty
        ↕
PURCHASE_IN Movement qty

OPENING
+ RETURN_IN
+ PURCHASE_IN
- OUT
        =
Ending Inventory
```

검증 항목에는 다음이 포함된다.

- Inventory 1,530,000 조합
- 상품×창고 중복
- NULL 재고
- 음수 재고
- Ledger ending ↔ `inventory_v2`
- Source quantity ↔ Movement quantity
- Ending Inventory 합계

---

## 6. Exact Lineage 검증

### `run_remaining_freeze_lineage_inventory_checks.py`

Canonical Fact와 Stock Movement 사이의 실제 Line-level 연결을 검증한다.

주요 검증:

### XDM-004

```text
Catalog / Web Sales Line
→ OUT Stock Movement
```

확인:

- missing movement
- extra movement
- join cardinality
- date
- warehouse
- quantity

### XDM-005

```text
Catalog / Web Return Line
→ RETURN_IN Stock Movement
```

동일하게 Line-level attribute까지 비교한다.

### XDM-006

```text
Inbound Receipt Line
→ PURCHASE_IN Stock Movement
```

64개 Bucket을 순회하면서 검증한다.

### INV-006

각 상품×창고 Movement를 시간순으로 누적하여:

```text
running inventory < 0
```

인 시점이 존재하는지 검증한다.

### INV-008

Generator가 만든 Ending Inventory와 최종 `inventory_v2`를 상품×창고 단위로 정확히 비교한다.

최종 Data Freeze에서는 Generator ↔ Ledger Inventory mismatch가 **0**이었다.

---

## 7. Historical Reconstruction Replay

### `run_historical_reconstruction_deep_check_all.py`

64개 Bucket 전체에 대해 발주 재구성 정책을 다시 실행하여 생성 결과와 비교한다.

검증 항목:

### OPN-005

Opening Inventory를 Replenishment Policy와 초기 Lead-Time Window를 이용해 독립적으로 다시 계산한다.

### PO-007

Projected Ending Stock이 Reorder Point 이상인데도 발주가 생성된 경우를 찾는다.

### PO-008

정책상 필요한 발주량을 다시 계산한다.

```text
target_stock
- projected_stock
→ MOQ 단위 올림
```

후 실제 생성 발주량과 비교한다.

### PO-013

전체 Purchase Order Line의 `po_line_id` 중복 여부를 검증한다.

---

## 8. Bucket 0 심층 검증

### `sql/historical_reconstruction_deep_check_bucket0.sql`

전체 64개 Bucket 검증 전에 동일 정책을 Bucket 0에 대해 제한적으로 검증한 SQL이다.

검증 범위:

- OPN-005
- PO-007
- PO-008
- Bucket 내부 PO Line ID 중복

최종 전체 검증은 `run_historical_reconstruction_deep_check_all.py`가 담당한다.

---

## 9. Provenance 검증

### `sql/provenance.sql`

Canonical Fact의 provenance 값과 허용 provenance 종류를 검증한다.

주요 구분:

```text
ORIGINAL
EXACT_RECOVERY
DETERMINISTIC_ENRICHMENT
BUSINESS_POLICY
```

---

### `sql/provenance_deep.sql`

Raw TPC-DS와 ETL 정책으로부터 값을 독립적으로 다시 계산하여 provenance별 결과를 검증한다.

주요 검증:

- ORIGINAL 값이 Raw Source와 동일한지
- EXACT_RECOVERY가 독립 재계산과 동일한지
- DETERMINISTIC_ENRICHMENT가 Stable Key 재계산과 동일한지
- Return Warehouse Business Policy가 정의한 방식으로 적용되었는지
- Policy ID / Version이 존재하는지

---

## 10. Temporal Causality

### `sql/temporal.sql`

생성된 물류 이벤트의 시간적 인과관계를 검증한다.

주요 확인:

- Receipt가 PO보다 먼저 발생하지 않음
- 필수 생성 날짜가 NULL이 아님
- PO가 Reconstruction 시작 이전에 생성되지 않음
- Movement / Receipt가 관측 Horizon 이후로 넘어가지 않음
- Expected Receipt가 정의된 재구성 기간을 벗어나지 않음

---

## 11. PURCHASE_IN Global Exact Check

### `sql/xdm006_global_receipt_purchase_in_check.sql`

64개 Bucket 전체의 Receipt Line과 PURCHASE_IN Movement를 **Bucket 번호가 같다고 가정하지 않고** Global Join하여 검증한다.

비교 항목:

```text
receipt_line_id
receipt_id
po_id
product
warehouse
date
quantity
```

확인:

- missing PURCHASE_IN
- extra PURCHASE_IN
- attribute mismatch
- duplicate movement reference

---

## 12. 실행 예시

64-Bucket Historical Reconstruction:

```powershell
python db\validation\run_historical_reconstruction_deep_check_all.py
```

Remaining Lineage / Inventory:

```powershell
python db\validation\run_remaining_freeze_lineage_inventory_checks.py
```

개별 DuckDB SQL은 로컬 환경의:

```text
D:\logistics-data\raw
D:\logistics-data\curated
```

경로를 기준으로 작성되어 있다.

다른 환경에서 실행할 경우 SQL 내부 경로를 해당 데이터 위치에 맞게 변경해야 한다.

---

## 13. 검증 원칙

Data Freeze 검증에서는 단순한 Row Count만 확인하지 않는다.

최종 검증은 다음 세 가지를 구분한다.

1. **Structural Integrity**
   - PK 성격의 식별자
   - 중복
   - NULL
   - FK / 관계
   - 수량 범위

2. **Business Consistency**
   - 재고 음수 방지
   - 발주 정책
   - 입고와 발주의 관계
   - 시간적 인과관계

3. **Cross-Dataset Reconciliation**
   - Sales ↔ OUT
   - Returns ↔ RETURN_IN
   - Receipt ↔ PURCHASE_IN
   - Movement Ledger ↔ Ending Inventory
   - Generator Output ↔ Final Inventory

따라서 Data Freeze v1의 최종 기준은 단순히 파일 생성 성공이 아니라 **원천 데이터, 재구성 정책, Movement Ledger, 최종 Inventory가 서로 일치하는 상태**다.
