# Schema v2 ERD

> **Status:** Schema v2 logical model finalized
> **Table set:** 15 tables
> **Scope:** 이 문서는 최종 논리 엔터티, 업무 Grain, PK/FK 관계를 확정한다.
> MySQL의 세부 데이터 타입, CHECK, UNIQUE, INDEX 및 일부 Canonical Sales/Returns의 물리 컬럼 매핑은 `schema-v2.sql`에서 확정한다.

---

## 1. 설계 목적

Data Freeze v1이 완료된 Canonical Operational Dataset을 기준으로 MySQL Service DB의 최종 논리 구조를 정의한다.

전체 5년 대용량 상세 데이터는 Parquet/HDFS에 보존하고, MySQL은 다음 목적으로 사용한다.

- 서비스/API 조회
- 현재 재고 관리
- 입출고 Transaction
- 발주/입고 업무
- 판매/반품 조회
- MCP/LLM 데이터 조회
- Dashboard/Serving 지표 조회

Schema v2는 총 **15개 테이블**로 구성한다.

| 영역 | 테이블 수 |
|---|---:|
| Master | 4 |
| Inventory / Serving | 4 |
| Sales / Return | 3 |
| Procurement / Receiving | 4 |
| **Total** | **15** |

---

# 2. ERD

```mermaid
erDiagram

    PRODUCTS {
        BIGINT product_id PK
        BIGINT source_item_sk UK
        VARCHAR source_item_id UK
        VARCHAR sku UK
        VARCHAR name
        VARCHAR category
        VARCHAR product_class
        DECIMAL current_price
        BOOLEAN is_active
        TIMESTAMP created_at
        TIMESTAMP updated_at
    }

    WAREHOUSES {
        SMALLINT warehouse_id PK
        BIGINT source_warehouse_sk UK
        VARCHAR source_warehouse_id UK
        VARCHAR warehouse_code UK
        VARCHAR name
        VARCHAR city
        VARCHAR state
        VARCHAR zip_code
        VARCHAR country
        BOOLEAN is_active
        TIMESTAMP created_at
        TIMESTAMP updated_at
    }

    SUPPLIERS {
        INT supplier_id PK
        VARCHAR supplier_code UK
        VARCHAR supplier_name
        INT source_manufacturer_id
        VARCHAR provenance
    }

    PRODUCT_SUPPLIERS {
        BIGINT product_id PK,FK
        INT supplier_id PK,FK
        DECIMAL procurement_unit_cost
        VARCHAR supplier_assignment_basis
        VARCHAR cost_basis_source
        BIGINT fallback_observation_count
        VARCHAR supplier_provenance
        VARCHAR cost_provenance
    }

    INVENTORY {
        BIGINT product_id PK,FK
        SMALLINT warehouse_id PK,FK
        BIGINT quantity_on_hand
        TIMESTAMP updated_at
    }

    REPLENISHMENT_POLICIES {
        BIGINT product_id PK,FK
        SMALLINT warehouse_id PK,FK
        BIGINT safety_stock
        BIGINT reorder_point
        BIGINT target_stock
        BIGINT moq
        INT lead_time_days
        INT review_period_days
        VARCHAR policy_version
        VARCHAR provenance
    }

    PRODUCT_WAREHOUSE_METRICS {
        BIGINT product_id PK,FK
        SMALLINT warehouse_id PK,FK
        BIGINT total_outbound_qty
        BIGINT active_ship_days
        DECIMAL avg_daily_outbound
        BIGINT total_return_qty
        DECIMAL return_rate
        TIMESTAMP calculated_at
    }

    SALES_ORDERS {
        BIGINT sales_order_id PK
        VARCHAR source_channel
        BIGINT source_order_number
    }

    SALES_ORDER_LINES {
        BIGINT sales_order_line_id PK
        BIGINT sales_order_id FK
        BIGINT product_id FK
        SMALLINT warehouse_id FK
        BIGINT source_item_sk
        DATE sold_date
        DATE ship_date
        BIGINT quantity
        VARCHAR sold_date_provenance
        VARCHAR ship_date_provenance
        VARCHAR warehouse_provenance
        VARCHAR quantity_provenance
    }

    SALES_RETURNS {
        BIGINT sales_return_id PK
        BIGINT sales_order_line_id FK
        SMALLINT warehouse_id FK
        DATE return_date
        BIGINT return_quantity
        VARCHAR return_reason
        VARCHAR return_date_provenance
        VARCHAR warehouse_provenance
        VARCHAR quantity_provenance
    }

    PURCHASE_ORDERS {
        BIGINT po_id PK
        INT supplier_id FK
        SMALLINT warehouse_id FK
        DATE po_date
        VARCHAR status
    }

    PURCHASE_ORDER_LINES {
        BIGINT po_line_id PK
        BIGINT po_id FK
        BIGINT product_id FK
        DATE expected_receipt_date
        BIGINT ordered_quantity
        DECIMAL procurement_unit_cost
        DECIMAL line_amount
        VARCHAR policy_version
        VARCHAR provenance
    }

    INBOUND_RECEIPTS {
        BIGINT receipt_id PK
        BIGINT po_id FK
        DATE receipt_date
        VARCHAR provenance
    }

    INBOUND_RECEIPT_LINES {
        BIGINT receipt_line_id PK
        BIGINT receipt_id FK
        BIGINT po_line_id FK
        BIGINT received_quantity
        DECIMAL procurement_unit_cost
        DECIMAL line_amount
        VARCHAR provenance
    }

    STOCK_MOVEMENTS {
        BIGINT movement_id PK
        BIGINT product_id FK
        SMALLINT warehouse_id FK
        DATE movement_date
        INT event_order
        VARCHAR movement_type
        BIGINT quantity_delta
        BIGINT before_quantity
        BIGINT after_quantity
        BIGINT sales_order_line_id FK
        BIGINT sales_return_id FK
        BIGINT inbound_receipt_line_id FK
        VARCHAR reference_type
        VARCHAR reference_id
        VARCHAR reason
        VARCHAR provenance
        TIMESTAMP created_at
    }


    PRODUCTS ||--o{ PRODUCT_SUPPLIERS : has
    SUPPLIERS ||--o{ PRODUCT_SUPPLIERS : supplies

    PRODUCTS ||--o{ INVENTORY : stocked_as
    WAREHOUSES ||--o{ INVENTORY : holds

    PRODUCTS ||--o{ REPLENISHMENT_POLICIES : governed_by
    WAREHOUSES ||--o{ REPLENISHMENT_POLICIES : applies_at

    PRODUCTS ||--o{ PRODUCT_WAREHOUSE_METRICS : measured_for
    WAREHOUSES ||--o{ PRODUCT_WAREHOUSE_METRICS : measured_at

    SALES_ORDERS ||--|{ SALES_ORDER_LINES : contains
    PRODUCTS ||--o{ SALES_ORDER_LINES : sold_as
    WAREHOUSES ||--o{ SALES_ORDER_LINES : ships_from

    SALES_ORDER_LINES ||--o{ SALES_RETURNS : may_return
    WAREHOUSES ||--o{ SALES_RETURNS : returned_to

    SUPPLIERS ||--o{ PURCHASE_ORDERS : receives_order
    WAREHOUSES ||--o{ PURCHASE_ORDERS : destination

    PURCHASE_ORDERS ||--|{ PURCHASE_ORDER_LINES : contains
    PRODUCTS ||--o{ PURCHASE_ORDER_LINES : orders

    PURCHASE_ORDERS ||--o{ INBOUND_RECEIPTS : fulfilled_by
    INBOUND_RECEIPTS ||--|{ INBOUND_RECEIPT_LINES : contains
    PURCHASE_ORDER_LINES ||--o{ INBOUND_RECEIPT_LINES : received_against

    PRODUCTS ||--o{ STOCK_MOVEMENTS : moves
    WAREHOUSES ||--o{ STOCK_MOVEMENTS : occurs_at

    SALES_ORDER_LINES o|--o| STOCK_MOVEMENTS : evidence_for_OUT
    SALES_RETURNS o|--o| STOCK_MOVEMENTS : evidence_for_RETURN_IN
    INBOUND_RECEIPT_LINES o|--o| STOCK_MOVEMENTS : evidence_for_PURCHASE_IN
```

---

# 3. Master 영역

## 3.1 `products`

현재 논리 상품을 관리한다.

**Grain**

> 상품 1개 = 1 row

TPC-DS Item SCD의 과거 버전은 MySQL에서 별도 상품으로 관리하지 않고, Data Freeze 과정에서 확정한 Current Logical Product 기준으로 통합한다.

주요 원본 추적키:

- `source_item_sk`
- `source_item_id`

`wholesale_cost`는 상품 자체의 고정 속성으로 두지 않는다.

조달 원가는 공급사와 상품의 관계에서 발생하므로 `product_suppliers.procurement_unit_cost`로 관리한다.

---

## 3.2 `warehouses`

창고 Master를 관리한다.

**Grain**

> 창고 1개 = 1 row

Data Freeze 기준 15개 Warehouse를 서비스 내부 `warehouse_id`와 원본 추적키로 연결한다.

---

## 3.3 `suppliers`

공급사 Master를 관리한다.

**Grain**

> 공급사 1개 = 1 row

`source_manufacturer_id`는 Synthetic Supplier 생성의 원본 lineage를 보존하기 위한 값이다.

상품에 어떤 공급사를 배정했는지를 설명하는 `supplier_assignment_basis`는 Supplier 자체 속성이 아니므로 `product_suppliers`에서 관리한다.

---

## 3.4 `product_suppliers`

상품과 공급사의 조달 관계를 관리한다.

**Grain**

> 상품 × 공급사 관계 1개 = 1 row

복합 Primary Key:

```text
(product_id, supplier_id)
```

여기에 다음 조달 정보를 함께 관리한다.

- Procurement Unit Cost
- Supplier Assignment Basis
- Cost Basis Source
- Fallback Observation Count
- Provenance

현재 Freeze 데이터에서는 상품당 지정 공급사가 하나이지만, 물리 스키마에서는 향후 복수 공급사를 허용할 수 있도록 N:M 구조를 유지한다.

---

# 4. Inventory / Serving 영역

## 4.1 `inventory`

현재 운영 재고의 Source of Truth이다.

**Grain**

> 상품 × 창고 = 1 row

복합 Primary Key:

```text
(product_id, warehouse_id)
```

핵심 원칙:

```text
quantity_on_hand >= 0
```

현재 재고 수량을 다른 테이블에 중복 저장하지 않는다.

---

## 4.2 `replenishment_policies`

상품·창고별 재주문 정책을 관리한다.

**Grain**

> 상품 × 창고의 현재 Replenishment Policy = 1 row

주요 정책:

- Safety Stock
- Reorder Point
- Target Stock
- MOQ
- Lead Time
- Review Period
- Policy Version

이 테이블은 분석 지표 테이블과 분리한다.

```text
replenishment_policies
= 무엇을 기준으로 발주할 것인가

product_warehouse_metrics
= 실제 데이터에서 어떤 결과가 관측되었는가
```

---

## 4.3 `product_warehouse_metrics`

Spark ETL 결과 중 서비스·Dashboard·LLM에서 반복 조회할 상품×창고 단위의 요약 지표를 저장한다.

**Grain**

> 상품 × 창고의 현재 Serving Metrics = 1 row

예:

- 총 출고량
- 출고 활성 일수
- 평균 일 출고량
- 총 반품량
- 반품률

이 테이블은 분석·조회 최적화를 위한 Serving Table이며 Transaction의 Source of Truth가 아니다.

현재재고는 `inventory`에서 조회한다.

---

## 4.4 `stock_movements`

모든 재고 증감 사건의 Ledger이다.

**Grain**

> 재고 변경 사건 1개 = 1 row

Data Freeze의 Canonical Movement Type:

- `OPENING`
- `OUT`
- `RETURN_IN`
- `PURCHASE_IN`
- `ADJUST`

방향 규칙:

```text
OUT          < 0
RETURN_IN    > 0
PURCHASE_IN  > 0
OPENING     >= 0
ADJUST        ± 가능
```

`movement_date`는 업무 사건 발생일이고, `created_at`은 MySQL Record 생성 시각이다.

따라서 두 컬럼은 같은 의미가 아니다.

### Historical / Live Movement 호환

Freeze된 역사 Movement에는 `before_quantity`, `after_quantity`가 존재하지 않으므로 NULL을 허용한다.

실시간 Transaction으로 발생하는 재고 변경에서는 다음을 기록한다.

```text
before_quantity
quantity_delta
after_quantity
```

기존 API 호환과 수동 운영 이벤트 추적을 위해 다음 컬럼도 유지한다.

```text
reference_type
reference_id
reason
```

---

# 5. Sales / Return 영역

## 5.1 `sales_orders`

판매 주문 Header를 관리한다.

**Grain**

> Source Channel의 주문번호 1개 = 1 row

식별 기준:

```text
(source_channel, source_order_number)
```

조합은 UNIQUE로 관리한다.

`source_channel`의 대표값:

- `CATALOG`
- `WEB`

판매일은 Data Freeze에서 Line-Level로 Canonicalization 했으므로 Header에 올리지 않고 `sales_order_lines.sold_date`에 저장한다.

---

## 5.2 `sales_order_lines`

Canonical Sales의 실제 업무 Grain이다.

**Grain**

> 판매 상품 Line 1개 = 1 row

주요 관계:

```text
sales_orders
    ↓
sales_order_lines
    ├─ products
    └─ warehouses
```

주요 값:

- Sold Date
- Ship Date
- Warehouse
- Quantity

Data Freeze에서 보완·복구된 핵심값의 provenance도 Line 단위로 보존한다.

```text
sold_date_provenance
ship_date_provenance
warehouse_provenance
quantity_provenance
```

---

## 5.3 `sales_returns`

판매 Line에 대한 반품 사건을 관리한다.

**Grain**

> 반품 사건 1개 = 1 row

관계:

```text
sales_order_lines 1 : N sales_returns
```

하나의 판매 Line에서 여러 차례 부분 반품이 발생할 수 있으므로 1:N을 허용한다.

누적 반품량은 원 판매 수량을 초과할 수 없다.

```text
SUM(return_quantity)
<= sales_order_lines.quantity
```

`return_reason`은 Data Freeze 정책에 따라 NULL을 허용할 수 있다.

---

# 6. Procurement / Receiving 영역

## 6.1 `purchase_orders`

공급사에 대한 발주 Header를 관리한다.

**Grain**

> Purchase Order 1개 = 1 row

주요 관계:

```text
supplier
    ↓
purchase_order
    ↓
destination warehouse
```

PO의 업무 상태는 `status`에서 관리한다.

예:

- OPEN
- PARTIALLY_RECEIVED
- COMPLETED

정확한 Status 값과 CHECK Constraint는 `schema-v2.sql`에서 확정한다.

---

## 6.2 `purchase_order_lines`

Purchase Order의 상품별 발주 내용을 관리한다.

**Grain**

> PO Line 1개 = 1 row

Frozen `purchase_order_lines_v2`의 핵심값을 반영한다.

- Ordered Quantity
- Procurement Unit Cost
- Line Amount
- Expected Receipt Date

`expected_receipt_date`는 상품×창고 Replenishment Policy의 Lead Time 영향을 받는 Line-Level 값이므로 PO Header가 아니라 PO Line에 둔다.

PO 생성에 사용된 정책을 추적하기 위해 다음 값을 보존한다.

```text
policy_version
provenance
```

상품의 Supplier 적합성은 해당 PO의 Supplier와 `product_suppliers` 관계를 기준으로 검증한다.

구체적인 FK/Constraint 구현 방식은 `schema-v2.sql`에서 확정한다.

---

## 6.3 `inbound_receipts`

실제 입고 사건의 Header를 관리한다.

**Grain**

> Receipt 1개 = 1 row

관계:

```text
purchase_orders
    1
    │
    N
inbound_receipts
```

하나의 PO를 여러 차례 나누어 입고할 수 있다.

---

## 6.4 `inbound_receipt_lines`

실제 입고된 PO Line 단위 수량을 관리한다.

**Grain**

> Receipt Line 1개 = 1 row

관계:

```text
inbound_receipts
      ↓
inbound_receipt_lines
      ↓
purchase_order_lines
```

상품은 `purchase_order_lines`를 통해 결정되므로 `product_id`를 중복 저장하지 않는다.

다음 제약을 유지한다.

```text
received_quantity > 0

cumulative received_quantity
<= purchase_order_lines.ordered_quantity
```

하나의 PO Line을 여러 Receipt Line으로 나누어 입고할 수 있다.

---

# 7. Stock Movement와 업무 근거의 연결

`stock_movements`는 재고를 바꾼 업무 사건과 직접 연결한다.

## OUT

```text
sales_order_lines
       │
       ↓
stock_movements
movement_type = OUT
```

`stock_movements.sales_order_line_id`를 사용한다.

---

## RETURN_IN

```text
sales_returns
       │
       ↓
stock_movements
movement_type = RETURN_IN
```

`stock_movements.sales_return_id`를 사용한다.

---

## PURCHASE_IN

```text
inbound_receipt_lines
       │
       ↓
stock_movements
movement_type = PURCHASE_IN
```

`stock_movements.inbound_receipt_line_id`를 사용한다.

---

## OPENING

Opening Inventory로 생성된 최초 Ledger Event이다.

```text
sales_order_line_id      = NULL
sales_return_id          = NULL
inbound_receipt_line_id  = NULL
```

---

## ADJUST

업무상 명시적인 재고 조정이다.

관련 업무 FK가 없을 수 있지만 조정 사유를 반드시 남긴다.

```text
reason IS NOT NULL
```

---

# 8. Movement 업무근거 FK 규칙

세 업무 FK는 모두 nullable이지만 `movement_type`에 따라 의미를 가진다.

| Movement Type | Sales Line | Return | Receipt Line |
|---|---:|---:|---:|
| `OUT` | 필수 | NULL | NULL |
| `RETURN_IN` | NULL | 필수 | NULL |
| `PURCHASE_IN` | NULL | NULL | 필수 |
| `OPENING` | NULL | NULL | NULL |
| `ADJUST` | NULL | NULL | NULL |

즉 정상적인 Canonical Movement에서 서로 다른 업무 근거 FK가 동시에 채워지지 않는다.

이 규칙의 MySQL CHECK 구현은 `schema-v2.sql`에서 정의한다.

---

# 9. 전체 업무 흐름

## 판매 / 출고

```text
sales_orders
    ↓
sales_order_lines
    ↓
stock_movements (OUT)
    ↓
inventory 감소
```

---

## 반품 / 재입고

```text
sales_order_lines
    ↓
sales_returns
    ↓
stock_movements (RETURN_IN)
    ↓
inventory 증가
```

---

## 재주문 / 발주 / 입고

```text
inventory
    +
replenishment_policies
    +
product_warehouse_metrics
        ↓
재주문 조건 판단
        ↓
purchase_orders
        ↓
purchase_order_lines
        ↓
inbound_receipts
        ↓
inbound_receipt_lines
        ↓
stock_movements (PURCHASE_IN)
        ↓
inventory 증가
```

---

# 10. MySQL에서 관리하지 않는 Data Freeze 산출물

다음 데이터는 Data Freeze 또는 ETL에 필요하지만 독립된 MySQL Service Table로 만들지 않는다.

| Dataset | 처리 |
|---|---|
| `item_current_map` | ETL/SCD Mapping |
| `date_key_map` | ETL Date Mapping |
| `procurement_cost_basis` | `product_suppliers`로 흡수 |
| `opening_inventory_v2` | `OPENING` Movement 생성 근거 |
| `ending_inventory_v2` | 최종 `inventory` 생성 근거 |
| Canonical Patch Tables | Final Canonical Sales/Returns 생성용 |
| Raw TPC-DS Inventory Snapshot | Operational Inventory로 직접 사용하지 않음 |

이 데이터는 필요한 경우 Parquet/HDFS 및 Audit/Support Dataset으로 보존한다.

---

# 11. Schema v2 최종 테이블 목록

1. `products`
2. `warehouses`
3. `suppliers`
4. `product_suppliers`
5. `inventory`
6. `replenishment_policies`
7. `product_warehouse_metrics`
8. `stock_movements`
9. `sales_orders`
10. `sales_order_lines`
11. `sales_returns`
12. `purchase_orders`
13. `purchase_order_lines`
14. `inbound_receipts`
15. `inbound_receipt_lines`

이 15개 테이블을 **Schema v2의 최종 논리 모델**로 사용한다.

이후 변경은 새로운 업무 요구사항이 추가되거나, 물리 DDL 작성 과정에서 데이터 타입·Constraint·Index를 조정하는 경우에 한한다.
