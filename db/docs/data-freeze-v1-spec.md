# Data Freeze v1 Specification

> Status: FINAL / DATA FREEZE v1 COMPLETED
> Final Freeze는 대용량 분석용 기준 데이터셋이며, MySQL Schema v2 Serving DB는 별도의 운영 계층으로 관리한다.

## Purpose

Data Freeze v1 is the final quality gate for the canonical operational logistics dataset before Parquet/HDFS/Spark serving transforms and final MySQL Schema v2 design.

A PASS means:
- raw source identity and integrity are recorded;
- canonical sales/returns preserve source coverage;
- every non-original critical value has explicit provenance;
- synthetic procurement/replenishment/movement logic is deterministic and policy-versioned;
- cross-domain quantities reconcile exactly;
- full-period stock ledger reconstructs operational inventory exactly;
- chronological running inventory never becomes negative;
- BLOCKER failures are zero;
- every WARNING has a written review decision.

## Authoritative decisions

1. Raw source: TPC-DS SF100 DuckDB, current path `D:\logistics-data\raw\tpcds-sf100.db`.
2. Known raw size: 28,609,622,016 bytes.
3. Raw 24-table warehouse schema is read-only.
4. Raw TPC-DS `inventory` is a weekly generated snapshot grid, not a movement-derived operational ledger.
5. The 2002-12-26 raw inventory snapshot must NOT be used as the 1998 opening balance.
6. Full-period operational reconstruction is retained; do not pivot to a post-2002-only service timeline.
7. Warehouse operational reconstruction currently uses Catalog/Web channels. Do not silently treat store_sales as direct warehouse outbound.
8. Standalone `dsdgen` does not reproduce hidden official DuckDB random values exactly; do not use it for fake exact recovery.
9. TPC-DS `s_purchase` is a retail/store customer purchase source, not supplier procurement.
10. Supplier procurement, replenishment, receipts and complete movement are explicit project BUSINESS_POLICY extensions.

## Provenance contract

Allowed values only:
- ORIGINAL
- EXACT_RECOVERY
- DETERMINISTIC_ENRICHMENT
- BUSINESS_POLICY

Rules:
- non-original critical values require provenance;
- ORIGINAL must equal raw source;
- EXACT_RECOVERY must reproduce from the documented source relationship/equation;
- DETERMINISTIC_ENRICHMENT must reproduce from the same stable key and algorithm;
- BUSINESS_POLICY must reference a documented policy/version;
- undefined provenance is forbidden;
- allowed noncritical source NULLs remain allowed (for example, return reason may remain NULL).

## Severity

### BLOCKER
One failing BLOCKER => Data Freeze FAIL. Tolerance = 0.

### WARNING
Not automatically wrong, but Freeze cannot be approved until reviewed and documented.

### INFO
Audit statistics for manifest/report.

## Core invariants

### Source and coverage
Known source row counts:
- inventory 399,330,000
- store_sales 287,997,024
- catalog_sales 143,997,065
- web_sales 72,001,237
- store_returns 28,792,282
- catalog_returns 14,399,221
- web_returns 7,199,229
- item 204,000
- warehouse 15

Current logical universe:
- current products 102,000
- warehouses 15
- product×warehouse 1,530,000

Canonical coverage:
- canonical Catalog sales = 143,997,065
- canonical Web sales = 72,001,237
- canonical Catalog returns = 14,399,221
- canonical Web returns = 7,199,229
- raw business rows must not disappear or multiply unexpectedly.

### Demand and volatility
Demand profile must reconcile exactly to canonical outbound quantity.
Final volatility profile must cover 1,530,000 product×warehouse pairs and satisfy:
`median <= p95 <= p99 <= max`.

### Replenishment
Final Replenishment Policy v2 must be independently recalculable from documented inputs and a policy version.
Stored policy values must equal independent recalculation.

### Procurement and receipt
- ordered_quantity > 0
- unit_cost > 0
- cumulative received_quantity <= ordered_quantity
- receipt must reference a valid PO/PO line and obey the final lead-time policy.

### Movement
Final Freeze movement types:
- OPENING_BALANCE
- OUT
- RETURN_IN
- PURCHASE_IN

Direction:
- OUT < 0
- RETURN_IN > 0
- PURCHASE_IN > 0
- OPENING_BALANCE >= 0

Operational Serving DB에서 발생하는 수동 재고 변경은 별도 Schema v2 정책에 따라
`ADJUST`로 기록하며, Final Freeze의 5년 이력 생성 결과와 구분한다.

Every non-opening movement must have valid business evidence.

### Cross-domain reconciliation
At the final movement grain:
- canonical outbound quantity = abs(OUT movement quantity)
- canonical return quantity = RETURN_IN movement quantity
- receipt quantity = PURCHASE_IN movement quantity
Allowed difference: 0 units.

### Inventory ledger
For every product×warehouse:
`opening + purchase_in + return_in + adjustments - outbound = ending inventory`

Ledger ending must equal authoritative operational inventory exactly.

Chronological replay must produce:
`running inventory < 0` count = 0.

### Time horizon
Simulation end is not simply last outbound.
It must cover the latest of:
- last outbound;
- last return;
- last outstanding receipt.

### Determinism
No unseeded random, wall-clock dependent business values, nondeterministic row-order dependence, or execution-order side effects.

Same source + same code + same policy version must reproduce the same keys, row counts, aggregates and deterministic sample hashes.

## Final execution state

Data Freeze v1 생성 및 검증을 완료했다.

### Final handoff

- Dataset: 17종
- Parquet files: 585개
- Total size: 23,655,320,752 bytes
- 전체 전달 파일 SHA-256 비교: 585 / 585 일치
- Hadoop/Spark 담당자에게 Final Parquet Dataset 전달 완료

### Core results

- Products: 102,000
- Warehouses: 15
- Inventory: 1,530,000
- Stock Movements: 343,821,281
- Purchase Orders: 24,045,776
- Purchase Order Lines: 104,694,529
- Inbound Receipts: 24,045,776
- Inbound Receipt Lines: 104,694,529

### Stock Movement reconciliation

- OPENING_BALANCE: 1,530,000
- OUT: 215,998,302
- PURCHASE_IN: 104,694,529
- RETURN_IN: 21,598,450
- Total: 343,821,281

### Final validation

- Negative Inventory: 0
- Generator vs Ledger Inventory mismatch: 0
- Ledger ending inventory reconciliation: PASS
- Ending Inventory total quantity: 231,737,817
- Master / FK / orphan validation: PASS
- Final Dataset file count / byte size validation: PASS
- USB 전달본 SHA-256 verification: PASS

Final Dataset의 상세 Dataset별 Row Count 및 파일 정보는
`final-dataset-manifest.csv`를 기준으로 관리한다.

## Validation implementation rules

1. Validator is read-only.
2. SQL checks over the same large table should share a scan/CTE.
3. Do not run one 100M+ row full scan per CHECK_ID.
4. Runner orchestrates; DuckDB SQL performs large relational validation.
5. BLOCKER decisions are machine-evaluated where possible.
6. WARNING requires an explicit review record.
7. Final manifest records source hash, Git commit, policy version, rows, date ranges, file sizes, provenance distribution and results.

## Final PASS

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

## Relationship to Schema v2

Data Freeze v1과 MySQL Schema v2는 목적이 다르다.

### Data Freeze v1

- 5년 전체 이력 보존
- Parquet / HDFS / Spark 분석 기준 데이터
- 대용량 원장과 상세 사실 데이터 유지
- Hadoop/Spark 파이프라인의 authoritative handoff dataset

### MySQL Schema v2

- 서비스/API용 운영 데이터 계층
- 전체 5년 상세 데이터를 그대로 MySQL에 적재하지 않는다.
- 서비스에 필요한 범위와 집계·조회 구조를 사용한다.
- Transaction, Row Lock, Idempotency, API write path 등 운영 요구사항을 담당한다.

따라서 Final Freeze의 전체 데이터 규모와 MySQL Serving DB의 행 수는
동일할 필요가 없으며 두 계층의 검증 목적도 구분한다.
