# Hadoop / Spark 작업지시서

## 1. 전달 데이터

전달 폴더:

`logistics-data-freeze-v1-final/`

전체 약 **22GB**, 총 **17개 Dataset**입니다.

`final-dataset-manifest.csv`에 Dataset별 경로, Row Count, 파일 수, 용량, 검증 상태가 기록되어 있습니다.

### 전달 데이터 구성

| 구분 | Dataset | Row Count |
|---|---|---:|
| Master | products | 102,000 |
| Master | warehouses | 15 |
| Master | suppliers | 1,001 |
| Master | product_suppliers | 102,000 |
| Master | date_dim | 73,049 |
| Master | item_scd_map | 204,000 |
| Sales | catalog_sales | 143,997,065 |
| Sales | web_sales | 72,001,237 |
| Returns | catalog_returns | 14,399,221 |
| Returns | web_returns | 7,199,229 |
| Procurement | purchase_orders | 24,045,776 |
| Procurement | purchase_order_lines | 104,694,529 |
| Procurement | inbound_receipts | 24,045,776 |
| Procurement | inbound_receipt_lines | 104,694,529 |
| Inventory | stock_movements | 343,821,281 |
| Inventory | inventory | 1,530,000 |
| Inventory | replenishment_policies | 1,530,000 |

대용량 Dataset은 대부분 64개 bucket으로 partition되어 있습니다.

---

## 2. 데이터 상태

이 데이터는 **Data Freeze 완료된 Hadoop/Spark 입력 데이터**입니다.

TPC-DS 원본 `tpcds-sf100.db`는 별도로 필요하지 않습니다.

다음 항목까지 DB 담당에서 검증 완료했습니다.

- 주요 Dataset 원본/Curated ↔ Parquet Row Count 일치
- Product Master 102,000건 완전 일치
- 상품명 / Category / Class 결측 0
- 상품명 102,000건 고유
- Stock Movement 343,821,281건 검증
- Inventory 1,530,000건 검증
- Negative Inventory 0
- Ending Inventory 231,737,817
- Product / Warehouse / Supplier FK orphan 0
- PO Header ↔ PO Line orphan 0
- Receipt Header ↔ Receipt Line orphan 0
- Receipt Line ↔ PO Line orphan 0
- PURCHASE_IN ↔ Receipt Line orphan 0
- Item SCD 204,000 → Current Product 102,000 매핑 누락 0
- Sales / Returns의 Item / Warehouse / Date 매핑 누락 0
- Replenishment Policy 1,530,000건 검증 완료
- Raw DB를 attach하지 않은 상태에서 Final Parquet 간 연결성 검증 완료

따라서 **원본 데이터 재가공이나 데이터 보정은 하지 않고**, 전달된 Final Parquet을 Spark 입력으로 사용해 주세요.

---

# 3. 1단계 — HDFS 적재

전달받은 `final/` 디렉터리 구조를 가능한 한 그대로 유지해서 HDFS에 적재합니다.

예시:

```text
/logistics/data-freeze-v1/
├─ master/
├─ sales/
├─ returns/
├─ procurement/
└─ inventory/
```

환경에 따라 HDFS 루트 경로는 변경해도 되지만, 하위 Dataset 구조는 유지하는 것을 권장합니다.

### 적재 후 확인

다음을 확인해 주세요.

- HDFS 정상 접근
- 전체 Dataset 업로드 성공 여부
- Dataset별 파일 개수
- HDFS 전체 용량
- 누락 파일 여부
- 주요 Parquet 파일 정상 Read 여부

특히 64 bucket Dataset은 일부 bucket이 누락되지 않았는지 확인해 주세요.

---

# 4. 2단계 — Spark Load 검증

Spark에서 각 Dataset을 Parquet으로 읽습니다.

확인 항목:

- Schema 정상 추론
- 주요 컬럼 Type 확인
- Dataset별 Input Row Count
- Manifest Row Count와 일치 여부
- NULL 또는 비정상 Schema 여부

최소한 다음 대용량 Dataset의 Row Count는 반드시 기록해 주세요.

```text
catalog_sales          143,997,065
web_sales               72,001,237
catalog_returns          14,399,221
web_returns               7,199,229
purchase_order_lines    104,694,529
inbound_receipt_lines   104,694,529
stock_movements         343,821,281
inventory                 1,530,000
```

`final-dataset-manifest.csv`를 기준값으로 사용하면 됩니다.

---

# 5. Item / Product 처리 기준

TPC-DS Item은 SCD 구조입니다.

```text
원본 Item Row       204,000
현재 논리상품        102,000
```

과거 Sales / Returns의 Item Key는:

```text
source_item_sk
    ↓
item_scd_map.parquet
    ↓
current_item_sk
    ↓
products.parquet
```

순서로 현재 상품에 연결합니다.

`products.parquet`의 Product Master가 최종 상품 기준입니다.

Raw TPC-DS의 기존 상품명은 사용하지 않습니다.

---

# 6. Date 처리 기준

Sales / Returns에 존재하는 `*_date_sk`는:

```text
date_dim.parquet
```

의 `d_date_sk`를 기준으로 실제 날짜와 연결합니다.

Raw DB의 `date_dim`은 필요하지 않습니다.

---

# 7. Spark Transform

## Master

다음 Master를 Spark에서 정상 Load 및 Join 가능한 형태로 준비합니다.

- Product Master
- Warehouse Master
- Supplier Master
- Product-Supplier
- Item SCD Map
- Date Dimension

## Sales / Returns

Catalog + Web 데이터를 기준으로 최소 다음 집계를 생성해 주세요.

- 상품별 판매량
- 상품별 반품량
- 상품별 반품률

필요할 경우 Warehouse 단위까지 확장합니다.

## Procurement

다음 관계를 유지합니다.

```text
Purchase Order
    ↓
Purchase Order Line
    ↓
Inbound Receipt
    ↓
Inbound Receipt Line
```

PO / Receipt 데이터의 기존 Key를 임의로 재생성하지 않습니다.

## Inventory

다음을 처리합니다.

- Stock Movement Load
- Current Inventory Load
- Replenishment Policy Load
- Product × Warehouse 현재재고 확인

Stock Movement 유형은 다음과 같습니다.

```text
OPENING_BALANCE
OUT
RETURN_IN
PURCHASE_IN
```

---

# 8. Spark 결과 검증

Spark 처리 후 최소 다음을 기록해 주세요.

- Dataset별 Input Row Count
- Dataset별 Output Row Count
- 전체 처리 데이터 크기
- Spark Job Runtime
- Partition 개수
- Job 성공/실패 여부
- 재실행 가능 여부

가능하면 다음 값도 Final Parquet과 비교합니다.

- Sales 총량
- Returns 총량
- PO / Receipt 건수
- Stock Movement 건수
- Inventory 건수
- Product × Warehouse Sample

Spark 처리 과정에서 Row Count가 변경되는 Transform은 **왜 변경되었는지 기록**해 주세요.

---

# 9. Spark Curated 결과

MySQL에는 5년 전체 원천 상세 데이터를 모두 넣지 않고 서비스에 필요한 데이터만 적재할 예정입니다.

MySQL Serving DB의 클라우드 운영 배포 기준은 **적재 후 약 1~3GB 목표, 최대 5GB 이하**입니다. 이 기준은 원본 Parquet/CSV 크기가 아니라 MySQL에 실제 적재된 Serving DB 저장 규모를 의미합니다. 따라서 전체 상세 이력과 대용량 원장은 HDFS/Spark 계층에 유지하고, MySQL에는 API·Dashboard·MCP·LLM에서 반복 조회하거나 운영 Transaction에 필요한 데이터만 선별합니다.

따라서 Spark 결과는 가능하면 별도 Curated 경로에 저장해 주세요.

예시:

```text
/logistics/curated/
```

최소 후보:

```text
product_sales_summary
product_returns_summary
product_return_rate
product_warehouse_inventory
```

추가 Aggregate가 필요한 경우 DB 담당과 협의 후 생성합니다.

---

# 10. 하지 않아도 되는 작업

다음은 이미 DB 담당에서 완료했으므로 다시 수행하지 않아도 됩니다.

- TPC-DS Raw 데이터 정제
- 상품명 재생성
- Product Category / Class 결측 복구
- Supplier 생성
- PO / Receipt 생성
- Stock Movement 생성
- Operational Inventory 재생성
- Replenishment Policy 재생성
- 원본 데이터 무결성 검증 재수행

Spark 단계에서는 **전달받은 Final Parquet을 입력 기준 데이터로 사용**합니다.

---

# 11. DB 담당에게 전달해 줄 결과

Spark 작업 완료 후 다음 정보를 공유해 주세요.

1. HDFS 최종 Dataset 경로
2. Spark 실행 코드 또는 Script 위치
3. Spark Input / Output Row Count
4. Spark Job Runtime
5. 사용한 Partition 개수
6. 처리 중 발생한 오류 및 조치사항
7. Spark Curated Parquet 저장 경로
8. MySQL 적재 대상으로 사용할 수 있는 최종 Dataset 목록

이 결과를 받은 뒤 DB 담당에서 MySQL Service DB 적재 및 검증을 진행합니다.

---

## 최종 작업 흐름

```text
[DB / Data]
TPC-DS Raw
→ 정제 및 데이터 재구성
→ 무결성 검증
→ Final Parquet
→ Data Freeze
→ 전달 완료

        ↓

[Hadoop / Spark]
HDFS 적재
→ 적재 검증
→ Spark Load
→ Spark Transform / Aggregate
→ Spark 결과 검증
→ Curated Parquet 생성

        ↓

[DB / Data]
Spark 결과 확인
→ MySQL Service DB 적재
→ MySQL 검증
→ API / Transaction / 성능 검증
```

**입력 기준 데이터는 `final-dataset-manifest.csv`에 기록된 Data Freeze v1입니다.**
