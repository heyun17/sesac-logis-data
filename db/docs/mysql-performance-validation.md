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


---

## 2026-10-23 대용량 로컬 벤치마크

기존 약 15만 건 Serving DB 측정과 별도로, 실제 Data Freeze v1의 `stock_movements`에서
결정적으로 추출한 대용량 샘플을 MySQL에 적재해 동일 조회 패턴을 다시 검증했다.

### 환경

- OS: Windows 10 Pro 10.0.19045
- CPU: 11th Gen Intel Core i7-1165G7 @ 2.80GHz
- CPU: 4 cores / 8 logical threads
- RAM: 31.73GB
- MySQL: 8.4.11
- MySQL 실행 형태: Docker
- `innodb_buffer_pool_size`: 128MB
- 원본 Parquet: D: HDD
- Benchmark DB: `sesac_benchmark`

Docker/WSL의 MySQL 물리 저장소가 Windows의 어느 물리 디스크에 매핑되는지는 별도로 확정하지 않았으므로,
본 결과를 NVMe 전용 성능 수치로 해석하지 않는다.

### Benchmark Dataset

- Source: Data Freeze v1 `stock_movements`
- Full Stock Movement: **343,821,281 rows**
- Benchmark: **3,484,104 rows**
- Full 대비 Row Count 비율: **약 1.01%**
- MySQL 적재 후 Table Size: **524.64 MiB**
  - Data: 445.00 MiB
  - Index: 79.64 MiB
- CSV Bulk Load: **1,748.70 sec / 29.15 min**
- Target: `product_id=12480`, `warehouse_id=15`
- Target Movement: **261 rows**
- Date Range: **1998-01-17 ~ 2003-06-09**

`information_schema.TABLES.TABLE_ROWS`는 InnoDB 추정치이므로 Row Count는
`COUNT(*) = 3,484,104`를 기준으로 기록했다.

Bulk Load 시간은 현재 로컬 환경의 관찰값이며 전체 Data Freeze 적재시간으로 단정하지 않는다.

### 대표 조회

```sql
SELECT
    movement_id,
    product_id,
    warehouse_id,
    movement_type,
    quantity_delta,
    movement_date
FROM sesac_benchmark.stock_movements_3484104
WHERE product_id = 12480
  AND warehouse_id = 15
ORDER BY movement_date DESC, movement_id DESC
LIMIT 20;
```

### 복합 인덱스 적용 전

보유 인덱스:

```text
PRIMARY(movement_id)
idx_bench_warehouse(warehouse_id)
```

실행계획:

```text
Limit 20
└─ Sort: movement_date DESC, movement_id DESC
   └─ Filter: product_id = 12480
      └─ Index lookup: idx_bench_warehouse(warehouse_id=15)
         actual rows = 231,690
```

실제 흐름:

- `warehouse_id=15` 후보 **231,690 rows** 탐색
- `product_id=12480` 필터 후 **261 rows**
- 최신순 LIMIT 20을 위해 별도 Sort 발생

워밍업 3회 후 10회 반복:

| 지표 | 결과 |
| --- | ---: |
| 평균 | **3,774.328 ms** |
| 중앙값 | **3,770.051 ms** |
| 최소 | 3,638.456 ms |
| 최대 | 3,953.357 ms |
| 표준편차 | 97.278 ms |

### 복합 인덱스 적용

추가 인덱스:

```sql
CREATE INDEX idx_bench_product_warehouse_date
ON sesac_benchmark.stock_movements_3484104
(product_id, warehouse_id, movement_date, movement_id);
```

- Index 생성 시간: **13.34 sec**

실행계획:

```text
Limit 20
└─ Index lookup using idx_bench_product_warehouse_date
   (product_id=12480, warehouse_id=15)
   reverse
```

특징:

- 상품 + 창고 범위를 복합 인덱스로 직접 탐색
- 최신순 정렬은 Reverse Index Scan으로 처리
- 별도 Sort 없음
- LIMIT 20에서 즉시 종료

워밍업 3회 후 10회 반복:

| 지표 | 결과 |
| --- | ---: |
| 평균 | **0.986 ms** |
| 중앙값 | **0.980 ms** |
| 최소 | 0.790 ms |
| 최대 | 1.174 ms |
| 표준편차 | 0.123 ms |

### 비교

| 항목 | 복합 인덱스 없음 | 복합 인덱스 사용 |
| --- | ---: | ---: |
| 전체 테이블 | 3,484,104 | 3,484,104 |
| 초기 후보 탐색 | 231,690 rows | 261-row key range |
| 별도 Sort | 발생 | 없음 |
| 평균 | 3,774.328 ms | 0.986 ms |
| 중앙값 | 3,770.051 ms | 0.980 ms |
| 최소 | 3,638.456 ms | 0.790 ms |
| 최대 | 3,953.357 ms | 1.174 ms |
| 평균 기준 개선 | - | **약 3,828배** |

`3,774.328 / 0.986 ≈ 3,828` 기준이다.

### 해석

대용량 샘플에서는 단일 `warehouse_id` 인덱스만으로는
23만 건 이상의 후보를 읽은 뒤 상품 조건을 필터링하고 정렬해야 했다.

반면 실제 조회 패턴과 정렬 순서에 맞춘

```text
(product_id, warehouse_id, movement_date, movement_id)
```

복합 인덱스는 상품·창고 범위를 직접 찾고 최신순 조회까지 인덱스 순서로 해결했다.

본 결과는 전체 343,821,281건을 MySQL에 적재한 결과가 아니라,
Data Freeze v1에서 추출한 **3,484,104건 실데이터 샘플**에 대한 로컬 MySQL 실측이다.



### 0.70M 규모 비교 벤치마크

3.48M 결과가 특정 규모에만 나타난 현상인지 확인하기 위해 같은 원본 테이블에서
결정적 조건 `MOD(product_id, 320) = 0`으로 **695,897 rows**를 추출해
동일한 조회 조건과 인덱스 구성을 다시 측정했다.

- Benchmark rows: **695,897**
- Target: `product_id=12480`, `warehouse_id=15`
- Target Movement: **261 rows**
- Date Range: **1998-01-17 ~ 2003-06-09**
- 초기 인덱스: `PRIMARY(movement_id)`, `idx_bench_warehouse(warehouse_id)`
- 표본 테이블 생성 시간: **26.57 sec**

복합 인덱스 적용 전 실행계획:

```text
Limit 20
└─ Sort: movement_date DESC, movement_id DESC
   └─ Filter: product_id = 12480
      └─ Index lookup: idx_bench_warehouse(warehouse_id=15)
         actual rows = 46,188
```

워밍업 3회 후 10회 반복:

| 지표 | 복합 인덱스 없음 |
| --- | ---: |
| 평균 | **83.779 ms** |
| 중앙값 | **83.306 ms** |
| 최소 | 64.228 ms |
| 최대 | 107.404 ms |
| 표준편차 | 15.648 ms |

동일한 복합 인덱스를 추가했다.

```sql
CREATE INDEX idx_bench_product_warehouse_date
ON stock_movements_695897
(product_id, warehouse_id, movement_date, movement_id);
```

- Index 생성 시간: **2.11 sec**

적용 후 실행계획:

```text
Limit 20
└─ Index lookup using idx_bench_product_warehouse_date
   (product_id=12480, warehouse_id=15)
   reverse
```

워밍업 3회 후 10회 반복:

| 지표 | 복합 인덱스 사용 |
| --- | ---: |
| 평균 | **1.163 ms** |
| 중앙값 | **1.132 ms** |
| 최소 | 1.078 ms |
| 최대 | 1.329 ms |
| 표준편차 | 0.087 ms |

평균 기준 개선 폭은 **약 72배**다.

### 규모별 비교

| Benchmark 규모 | 단일 warehouse 인덱스 | 복합 인덱스 | 평균 개선 |
| --- | ---: | ---: | ---: |
| 695,897 rows | 83.779 ms | 1.163 ms | 약 **72배** |
| 3,484,104 rows | 3,774.328 ms | 0.986 ms | 약 **3,828배** |

두 규모 모두 복합 인덱스 적용 후에는 별도 Sort가 사라지고,
상품·창고 조건을 직접 Index Lookup한 뒤 Reverse Scan으로 LIMIT 20을 반환했다.

약 5배 큰 3.48M 표본에서 단일 `warehouse_id` 인덱스의 후보 행도
46,188 → 231,690으로 약 5배 증가했다. 관찰된 평균 지연은 83.779 ms → 3,774.328 ms로
더 크게 악화됐지만, 이 차이는 InnoDB buffer pool 128MB, 캐시 상태, Docker 저장소,
디스크 I/O 등 로컬 실행환경의 영향을 함께 받은 결과다. 따라서
"데이터가 5배 늘면 항상 45배 느려진다"는 일반 법칙으로 해석하지 않는다.

반면 본 실험 범위에서는 복합 인덱스 적용 후 두 규모 모두 약 1 ms 수준을 유지했다.
이는 조회 조건과 정렬 순서를 함께 만족하는 복합 인덱스가 불필요한 후보 탐색과 정렬을
제거했기 때문으로 해석한다.
