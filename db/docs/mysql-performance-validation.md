# MySQL Performance Validation

## 목적

서비스에서 자주 사용하는 상품·창고별 최근 재고 변경 이력 조회를 대상으로  
조회 패턴에 맞춘 복합 인덱스의 효과를 검증한다.

## 테스트 환경

- MySQL: 8.4.11
- Database: Schema v2 Serving DB
- `stock_movements`: 150,624 rows
- 대표 조회 조건
  - `product_id = 100`
  - `warehouse_id = 1`
- 해당 상품×창고의 Stock Movement: 26 rows
- 조회 결과: 최근 20 rows

## 대상 인덱스

`idx_stock_movements_product_warehouse_date`

```sql
(product_id, warehouse_id, movement_date, movement_id)
```

## 대표 조회

```sql
SELECT
    movement_id,
    product_id,
    warehouse_id,
    movement_type,
    quantity_delta,
    movement_date
FROM stock_movements
WHERE product_id = 100
  AND warehouse_id = 1
ORDER BY movement_date DESC, movement_id DESC
LIMIT 20;
```

## EXPLAIN ANALYZE 결과

### 복합 인덱스 사용

`idx_stock_movements_product_warehouse_date`를 사용했다.

- `product_id = 100`, `warehouse_id = 1` 조건으로 직접 Index Lookup
- 인덱스를 역방향으로 탐색하여 최신순 결과 조회
- 별도의 Sort 없음
- 조회 대상 26 rows 중 LIMIT 20에서 종료
- 실제 실행시간: 약 1.93 ms

주요 실행계획:

```text
Limit: 20 rows
└─ Index lookup on stock_movements
   using idx_stock_movements_product_warehouse_date
   (product_id=100, warehouse_id=1)
   reverse scan
```

### 복합 인덱스 미사용

비교를 위해 다음과 같이 해당 복합 인덱스를 사용하지 못하도록 했다.

```sql
IGNORE INDEX (idx_stock_movements_product_warehouse_date)
```

결과:

- `warehouse_id` 단일 FK 인덱스 사용
- `warehouse_id = 1`에 해당하는 10,047 rows 탐색
- 이후 `product_id = 100` 조건으로 26 rows 필터링
- `movement_date DESC, movement_id DESC` 정렬을 위해 별도 Sort 발생
- 실제 실행시간: 약 79.1 ms

주요 실행계획:

```text
Limit: 20 rows
└─ Sort
   └─ Filter: product_id = 100
      └─ Index lookup using warehouse_id index
         actual rows = 10,047
```

## 반복 실행 결과

단일 실행의 캐시 및 순간적인 시스템 상태 영향을 줄이기 위해  
두 쿼리를 워밍업한 뒤 각각 5회 반복 실행했다.

| 조건 | 평균 | 최소 | 최대 |
| --- | ---: | ---: | ---: |
| 복합 인덱스 사용 | 1.404 ms | 1.261 ms | 1.596 ms |
| 복합 인덱스 미사용 | 19.307 ms | 15.544 ms | 25.531 ms |

평균 실행시간 기준:

- 복합 인덱스 사용: **1.404 ms**
- 복합 인덱스 미사용: **19.307 ms**
- 평균 성능 차이: **약 13.75배**

## 해석

복합 인덱스를 사용하지 않은 경우에도 전체 Table Scan이 발생한 것은 아니다.  
`warehouse_id`에 대한 단일 인덱스는 사용되었다.

하지만 상품과 창고를 함께 조건으로 조회하는 실제 서비스 패턴에서는  
창고 기준으로 먼저 10,047 rows를 탐색한 뒤 상품 조건을 추가로 필터링해야 했다.

반면 복합 인덱스는 다음 조회 조건을 한 번에 만족한다.

```text
product_id
→ warehouse_id
→ movement_date
→ movement_id
```

따라서 상품·창고 범위를 직접 찾고,  
날짜와 movement ID 순서도 인덱스가 제공하므로 별도의 정렬 작업이 필요하지 않았다.

## 결론

상품·창고별 최근 Stock Movement 조회에서는

`(product_id, warehouse_id, movement_date, movement_id)`

복합 인덱스가 실제 서비스 조회 조건과 정렬 패턴에 적합했다.

복합 인덱스 사용 시 불필요한 후보 행 탐색과 별도 정렬을 줄였으며,  
5회 반복 측정 평균 기준 약 **13.75배 빠른 조회 성능**을 확인했다.

본 결과는 약 15만 건 규모의 현재 Serving DB `stock_movements`를 기준으로 한  
서비스 조회 성능 검증 결과이다.

전체 Data Freeze의 `stock_movements` 343,821,281건을 대상으로 측정한 결과는 아니므로  
대용량 전체 데이터 성능 수치로 해석하지 않는다.
