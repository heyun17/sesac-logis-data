# Data Freeze v1 명세

> 상태: FINAL / DATA FREEZE v1 COMPLETED
> Final Freeze는 대용량 분석용 기준 데이터셋이며, MySQL Schema v2 Serving DB는 별도의 운영 계층으로 관리한다.

## 목적

Data Freeze v1은 Parquet/HDFS/Spark 서빙 변환 및 최종 MySQL Schema v2 설계에 앞서, 정규화된 운영 물류 데이터셋에 적용하는 최종 품질 게이트다.

PASS의 의미:
- 원본 소스의 식별 정보와 무결성이 기록되어 있다.
- 정규 판매/반품 데이터가 원본의 범위를 보존한다.
- 원본에 없는 모든 중요 값에는 명시적인 provenance가 있다.
- 합성한 조달/재보충/재고 이동 로직이 결정적이며 정책 버전으로 관리된다.
- 도메인 간 수량이 정확히 일치한다.
- 전체 기간 재고 원장이 운영 재고를 정확히 재구성한다.
- 시간순 누적 재고가 음수가 되지 않는다.
- BLOCKER 실패가 0건이다.
- 모든 WARNING에 검토 결정이 문서로 남아 있다.

## 확정 결정 사항

1. 원본 소스: TPC-DS SF100 DuckDB, 현재 경로 `D:\logistics-data\raw\tpcds-sf100.db`.
2. 확인된 원본 크기: 28,609,622,016 bytes.
3. 원본 24개 테이블의 warehouse 스키마는 읽기 전용으로 사용한다.
4. 원본 TPC-DS `inventory`는 주 단위로 생성된 스냅샷 격자이며, 재고 이동으로부터 파생된 운영 원장이 아니다.
5. 2002-12-26 원본 inventory 스냅샷을 1998년 opening balance로 사용해서는 안 된다.
6. 전체 기간 운영 이력 재구성을 유지하며, 2002년 이후만을 대상으로 하는 서비스 타임라인으로 전환하지 않는다.
7. 현재 창고 운영 이력 재구성은 Catalog/Web 채널을 사용한다. `store_sales`를 직접적인 창고 출고로 간주하지 않는다.
8. 독립 실행한 `dsdgen`은 공식 DuckDB에 숨겨진 난수 값을 정확히 재현하지 못하므로, 허위 exact recovery에 사용하지 않는다.
9. TPC-DS `s_purchase`는 공급사 조달 데이터가 아니라 소매점/매장 고객 구매 원본이다.
10. 공급사 조달, 재보충, 입고, 전체 재고 이동은 프로젝트에서 명시적으로 추가한 BUSINESS_POLICY 영역이다.

## Provenance 규약

허용 값:
- ORIGINAL
- EXACT_RECOVERY
- DETERMINISTIC_ENRICHMENT
- BUSINESS_POLICY

규칙:
- 원본에 없는 중요 값에는 provenance가 필요하다.
- ORIGINAL은 원본 소스와 동일해야 한다.
- EXACT_RECOVERY는 문서화된 원본 관계/수식으로 재현할 수 있어야 한다.
- DETERMINISTIC_ENRICHMENT는 동일한 안정 키와 알고리즘으로 재현할 수 있어야 한다.
- BUSINESS_POLICY는 문서화된 정책/버전을 참조해야 한다.
- 정의되지 않은 provenance는 허용하지 않는다.
- 허용된 비핵심 원본 NULL은 그대로 허용한다. 예: 반품 사유가 NULL일 수 있다.

## 심각도

### BLOCKER
BLOCKER가 하나라도 실패하면 Data Freeze는 FAIL이다. 허용 오차는 0이다.

### WARNING
자동으로 오류로 판정하지는 않지만, 검토 및 문서화가 완료되기 전에는 Freeze를 승인할 수 없다.

### INFO
Manifest/보고서용 감사 통계다.

## 핵심 불변조건

### 원본 및 범위
확인된 원본 행 수:
- inventory 399,330,000
- store_sales 287,997,024
- catalog_sales 143,997,065
- web_sales 72,001,237
- store_returns 28,792,282
- catalog_returns 14,399,221
- web_returns 7,199,229
- item 204,000
- warehouse 15

현재 논리적 데이터 범위:
- current products 102,000
- warehouses 15
- product×warehouse 1,530,000

정규 데이터 범위:
- canonical Catalog sales = 143,997,065
- canonical Web sales = 72,001,237
- canonical Catalog returns = 14,399,221
- canonical Web returns = 7,199,229
- 원본 비즈니스 행은 예상치 못하게 누락되거나 중복 증가해서는 안 된다.

### 수요 및 변동성
Demand profile은 정규 출고 수량과 정확히 일치해야 한다.
최종 volatility profile은 1,530,000개 product×warehouse 조합 전체를 포함하고 다음 조건을 만족해야 한다:
`median <= p95 <= p99 <= max`.

### 재보충
최종 Replenishment Policy v2는 문서화된 입력값과 정책 버전만으로 독립적으로 재계산할 수 있어야 한다.
저장된 정책 값은 독립 재계산 결과와 동일해야 한다.

### 조달 및 입고
- ordered_quantity > 0
- unit_cost > 0
- cumulative received_quantity <= ordered_quantity
- receipt는 유효한 PO/PO line을 참조하고 최종 lead-time 정책을 준수해야 한다.

### 재고 이동
Final Freeze의 movement type:
- OPENING_BALANCE
- OUT
- RETURN_IN
- PURCHASE_IN

방향:
- OUT < 0
- RETURN_IN > 0
- PURCHASE_IN > 0
- OPENING_BALANCE >= 0

Operational Serving DB에서 발생하는 수동 재고 변경은 별도 Schema v2 정책에 따라
`ADJUST`로 기록하며, Final Freeze의 5년 이력 생성 결과와 구분한다.

Opening movement를 제외한 모든 movement에는 유효한 비즈니스 근거가 있어야 한다.

### 도메인 간 정합성
최종 movement grain 기준:
- canonical outbound quantity = abs(OUT movement quantity)
- canonical return quantity = RETURN_IN movement quantity
- receipt quantity = PURCHASE_IN movement quantity
허용 차이: 0 units.

### 재고 원장
모든 product×warehouse 조합에 대해:
`opening + purchase_in + return_in + adjustments - outbound = ending inventory`

Ledger ending은 기준 운영 재고와 정확히 일치해야 한다.

시간순 replay 결과는 다음을 만족해야 한다:
`running inventory < 0` count = 0.

### 시간 범위
Simulation 종료 시점은 단순히 마지막 outbound 시점이 아니다.
다음 항목 중 가장 늦은 시점까지 포함해야 한다:
- 마지막 outbound
- 마지막 return
- 아직 처리되지 않은 마지막 receipt

### 결정성
seed가 없는 random, wall-clock에 의존하는 비즈니스 값, 비결정적인 행 순서 의존성, 실행 순서에 따른 부작용을 허용하지 않는다.

동일한 source + 동일한 code + 동일한 policy version은 동일한 key, row count, aggregate 및 deterministic sample hash를 재현해야 한다.

## 최종 실행 상태

Data Freeze v1 생성 및 검증을 완료했다.

### 최종 인계

- Dataset: 17종
- Parquet files: 585개
- Total size: 23,655,320,752 bytes
- 전체 전달 파일 SHA-256 비교: 585 / 585 일치
- Hadoop/Spark 담당자에게 Final Parquet Dataset 전달 완료

### 핵심 결과

- Products: 102,000
- Warehouses: 15
- Inventory: 1,530,000
- Stock Movements: 343,821,281
- Purchase Orders: 24,045,776
- Purchase Order Lines: 104,694,529
- Inbound Receipts: 24,045,776
- Inbound Receipt Lines: 104,694,529

### Stock Movement 정합성

- OPENING_BALANCE: 1,530,000
- OUT: 215,998,302
- PURCHASE_IN: 104,694,529
- RETURN_IN: 21,598,450
- Total: 343,821,281

### 최종 검증

- Negative Inventory: 0
- Generator vs Ledger Inventory mismatch: 0
- Ledger ending inventory reconciliation: PASS
- Ending Inventory total quantity: 231,737,817
- Master / FK / orphan validation: PASS
- Final Dataset file count / byte size validation: PASS
- USB 전달본 SHA-256 verification: PASS

Final Dataset의 상세 Dataset별 Row Count 및 파일 정보는
`final-dataset-manifest.csv`를 기준으로 관리한다.

## 검증 구현 규칙

1. Validator는 읽기 전용으로 동작한다.
2. 동일한 대용량 테이블을 검사하는 SQL check는 scan/CTE를 공유해야 한다.
3. CHECK_ID마다 1억 건 이상 테이블을 전체 스캔하지 않는다.
4. Runner는 실행 흐름을 조정하고, 대규모 관계형 검증은 DuckDB SQL이 수행한다.
5. 가능한 경우 BLOCKER 판정은 기계적으로 평가한다.
6. WARNING에는 명시적인 검토 기록이 필요하다.
7. 최종 manifest에는 source hash, Git commit, policy version, rows, date ranges, file sizes, provenance distribution 및 results를 기록한다.

## 최종 PASS

Data Freeze v1은 최종 검증 기준을 통과했다.

주요 승인 근거:

- Final Dataset 17종 생성 완료
- 재고 음수 0
- Generator ↔ Ledger Inventory mismatch 0
- Stock Movement ↔ Sales / Returns / Receipt 수량 정합성 확인
- Ending Inventory 231,737,817 일치
- Final Parquet 585개 파일 생성 및 용량 검증
- 전달본 전체 SHA-256 일치 확인

따라서 최종 상태는:

`DATA FREEZE v1: PASS`

## Schema v2와의 관계

Data Freeze v1과 MySQL Schema v2는 목적이 다르다.

### Data Freeze v1

- 5년 전체 이력 보존
- Parquet / HDFS / Spark 분석 기준 데이터
- 대용량 원장과 상세 사실 데이터 유지
- Hadoop/Spark 파이프라인의 기준 인계 데이터셋

### MySQL Schema v2

- 서비스/API용 운영 데이터 계층
- 전체 5년 상세 데이터를 그대로 MySQL에 적재하지 않는다.
- 서비스에 필요한 범위와 집계·조회 구조를 사용한다.
- Transaction, Row Lock, Idempotency, API write path 등 운영 요구사항을 담당한다.

따라서 Final Freeze의 전체 데이터 규모와 MySQL Serving DB의 행 수는
동일할 필요가 없으며 두 계층의 검증 목적도 구분한다.
