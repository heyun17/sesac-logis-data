# 1차 세미 프로젝트 Decision Log

> 프로젝트: 물류·재고관리 시스템 — Data / DB 담당 기록  
> 기록 범위: 2026-10-15 ~ 2026-10-23  
> 담당 범위: 물류 데이터 전처리·ETL, 대용량 데이터 파이프라인 설계·인계, MySQL DB 설계·관리, Transaction·동시성, FastAPI 연동  
>
> 이 문서는 최종 결과만 정리한 결과보고서가 아니라, 실제 프로젝트에서 발생한 **결정·문제·실패·수정·폐기·보류·구현·검증 과정**을 날짜순으로 기록한다.

---

# 2026-10-15 목요일 — 사업 시나리오에서 Data / DB 기술 문제 중심으로 방향을 잡음

## [초기안] ABC마트형 신발 매장을 기준으로 물류·재고관리 시스템을 구상

4인 팀 주제를 물류·재고관리로 정하고, 처음에는 `매장 1개 + 창고 1개`의 멀티브랜드 신발 매장을 가정했다. 실제 기업·시장 수치를 참고해 가상 시나리오라도 사업적으로 설명 가능하게 만들고 싶었다.

신발은 색상·사이즈별 재고가 달라지므로 재고 단위는 상품명이 아니라 **SKU×위치**로 봐야 한다고 정리했다.

## [방향 수정] 프로젝트 평가 기준을 재검토해 대용량·성능·장애 대응을 우선

프로젝트 평가 기준을 다시 검토한 결과 조회 속도, 대용량 처리, 장애 대응을 설명할 필요가 커졌고, `창고 1개 + 매장 1개`에 수십만~수백만 건을 억지로 넣는 것은 설명력이 약하다고 판단했다.

따라서 사업 설정을 완전히 버리지는 않되 다음 원칙을 세웠다.

> **성능 실험용 데이터도 왜 그 규모가 필요한지 설명할 수 있어야 한다.**

## [범위 확장] Data 담당을 단순 더미 생성이 아닌 ETL·DB·성능까지 가져가기로 함

`CSV 생성 → CRUD`만 하면 담당 역할이 너무 얕아질 수 있다고 봤다. 이후 목표를 데이터 전처리, ETL, DB 설계, Transaction·동시성, 인덱스·성능, API 연동까지 확장했다.

DB는 PostgreSQL도 검토했지만 팀 학습비용과 일정, InnoDB의 Transaction/Row Lock으로 필요한 실험을 수행할 수 있다는 점을 고려해 **MySQL**을 사용하기로 했다.

## [설계 원칙] 처음부터 테이블 수를 고정하지 않고 업무 전체를 본 뒤 줄이기로 함

상품·재고·입출고·공급사·발주·반품 등 후보가 빠르게 늘어났기 때문에 처음부터 “몇 개 테이블”을 목표로 하지 않았다.

```text
업무 전체 지도
→ 반드시 필요 / 있으면 좋음 / 확장용
→ 실제 데이터와 구현범위로 축소
```

방식으로 진행하기로 했다.

---

# 2026-10-16 금요일 — 공개 데이터 오디션과 Favorita 1차 선정

## [범위 수정] 신발 데이터 제약을 제거하고 물류 데이터 품질을 우선

업종을 고정하지 않고 Dunnhumby, Pakistan E-Commerce, Online Retail II, Instacart, H&M, Favorita 등을 실제 파일 기준으로 비교했다.

평가 기준은 상품·수량·시간·위치·판매/반품·재고 존재 여부, 관계형 모델링 가능성, 성능 실험 규모, 합성해야 할 핵심 업무의 양이었다. 대형 CSV는 pandas 전체 적재 대신 DuckDB 등 쿼리 방식으로 검사하기로 했다.

## [문제 발견] 대규모 거래 데이터와 재고 원장은 같은 것이 아니었음

여러 실제 Retail 데이터는 판매·주문은 풍부했지만 `stock-on-hand`, 창고별 재고, 발주, 입고, 공급업체가 없었다.

즉 **판매 데이터가 많다는 이유만으로 재고관리 시스템의 원천 데이터가 되는 것은 아니었다.**

## [범위 확장] Hadoop/Spark 적용을 위해 데이터 규모 기준을 추가

기술 범위에 Hadoop/Spark 적용이 포함되면서 데이터 규모 기준을 함께 적용했다.

```text
재고·거래 도메인 적합성
+
관계형 DB 실험 가능
+
Hadoop/Spark 사용이 납득되는 규모
```

가 동시에 필요해졌다. 데이터 탐색 과정에서 요구조건이 확장된 것이다.

## [1차 선택] Favorita를 가장 현실적인 실제 데이터 후보로 선정

Favorita는 약 **125,497,040행**, 54개 매장, 약 4,100개 상품의 `date×store×item` 판매 이력과 음수 `unit_sales` 기반 반품 표현을 제공했다.

개별 주문 ID가 없다는 약점은 Transaction 실험을 별도 서비스 DB에서 재현할 수 있다고 보고 수용했다. 다만 **현재재고·발주·입고·공급업체가 없는 문제는 실제 가공 단계에서 다시 판단**하기로 했다.

---

# 2026-10-17 토요일 — Favorita 폐기와 TPC-DS SF100 전환

## [문제 확대] Favorita를 재고 시스템으로 만들려면 핵심 업무 대부분을 합성해야 했음

실제 가공 구조를 설계해보니 Favorita에는 판매·매장·상품은 있지만 현재재고, 입고, 발주, 공급업체, 재고 이동 원장이 없었다.

결국 프로젝트 핵심 테이블을 대부분 새로 만들어야 해 **“실제 데이터를 쓴다”는 장점보다 합성 운영 데이터의 비중이 커지는 문제**가 생겼다.

## [폐기] Favorita를 최종 원본에서 제외하고 실제 재고가 있는 대규모 데이터를 다시 탐색

최종 조건을 다음처럼 강화했다.

- inventory/stock-on-hand 존재
- 상품과 위치 정보 존재
- Hadoop/Spark를 설명할 규모
- 즉시 다운로드 가능
- 승인·메일 대기 불가
- 작은 파일 단순 복제로 규모를 부풀리지 않음

Cainiao 등 실제 대규모 WMS 성격의 후보도 찾았지만 접근 승인·계약 문제가 있어 주말 안에 확보할 수 없었다. 반대로 공개 재고 데이터는 규모가 너무 작았다.

## [전환] 실제 기업 데이터 대신 표준 Synthetic Benchmark까지 후보 범위를 확대

실제 공개 데이터로 조건을 모두 만족시키기 어렵자 **TPC-DS**를 검토했다.

처음에는 “실데이터를 찾다가 왜 가짜 데이터를 쓰는가”가 문제였지만, TPC-DS는 임의 CSV가 아니라 대규모 데이터 처리·DB 성능 검증을 위해 설계된 표준 Benchmark라는 점이 달랐다.

## [최종 선택] TPC-DS SF100 채택

TPC-DS에는 inventory, warehouse, item, 다채널 sales/returns, 날짜 차원이 대규모로 일관되게 존재했다.

따라서:

> 실제 판매 데이터에 재고 대부분을 창작하는 것보다, **Synthetic Benchmark임을 명시하고 원래 존재하는 대규모 재고·판매 구조를 사용하는 편이 더 재현 가능하다.**

고 판단했다.

SF100 전체를 로컬 한 환경에 확보해 ETL하기로 했고, 협업에는 전체 데이터를 바로 사용하지 않고 이후 작은 Service Sample을 먼저 제공하기로 했다.

---

# 2026-10-18 일요일 — TPC-DS 원본 검증과 데이터셋 선택 근거 고정

## [검증] 26.64GB 원본과 핵심 Table 규모를 직접 확인

다운로드한 DuckDB에서 24개 테이블과 실제 행 수를 확인했다.

```text
inventory        399,330,000
store_sales      287,997,024
catalog_sales    143,997,065
web_sales         72,001,237
store_returns     28,792,282
catalog_returns   14,399,221
web_returns        7,199,229
item                 204,000
warehouse                 15
```

이 규모면 대용량 ETL과 성능 실험의 명분이 충분하다고 판단했다.

## [데이터 이해] Item 204,000행을 현재 상품 204,000개로 보지 않음

`item`의 논리 상품 ID는 102,000개였고 과거/현재 버전이 함께 존재하는 SCD 구조였다.

따라서 Serving Product Master는 **현재 논리 상품 102,000개**를 기준으로 구성하기로 했다.

## [문서화] TPC-DS가 Synthetic이라는 한계를 숨기지 않고 선택 이유를 기록

`dataset-selection.md`에 실제 데이터 선호 → Favorita 선정 → 합성 부담 발견 → 실제 WMS 접근 제약 확인 → TPC-DS 전환 과정을 남겼다.

Hadoop 적용 조건도 실제 결정 시점을 유지해 **데이터 탐색 과정에서 추가된 요구조건**으로 기록했다.

다음 단계는 다음 작업일에 협업 개발을 바로 시작할 수 있도록 Core Schema와 작은 Sample을 먼저 만드는 것으로 정했다.

---

# 2026-10-19 월요일 — Core Schema v1, Transaction, 동시성, FastAPI의 첫 Vertical Slice 완성

## [협업 우선] 전체 Pipeline보다 공용으로 사용할 작은 DB 계약을 먼저 완성

전체 SF100을 기다리게 하지 않고 `products / warehouses / inventory / stock_movements`를 Core Schema v1으로 정했다.

`build_team_sample.py`로:

```text
Products          100
Warehouses         15
Inventory        1,500
INIT Movements   1,500
```

을 반복 생성할 수 있게 했다. 불완전한 `brand`는 보기 좋게 만들기 위해 임의 합성하지 않고 보류했다.

## [구현] Docker MySQL 8.4에 실제 제약과 재현 가능한 Loader 적용

PK/FK/UNIQUE/CHECK/Index를 실제 MySQL에 적용하고 `.env` + 공통 연결 모듈로 접속정보를 분리했다.

`load_sample_mysql.py`로 테스트 후 언제든 같은 초기 상태를 다시 만들 수 있게 했다.

## [난관] 단순 재고 확인만으로는 동시 출고 Overselling을 막을 수 없음

입출고는 `inventory UPDATE`와 `stock_movements INSERT`를 하나의 Transaction으로 묶었다.

하지만 재고 100에 OUT 80 두 건이 동시에 들어오면 둘 다 변경 전 100을 읽을 수 있어 `SELECT ... FOR UPDATE`로 행을 잠근 뒤 수량을 다시 확인하도록 변경했다.

동시성 테스트에서 한 요청만 성공하고 음수재고와 잘못된 Movement가 남지 않는 것을 확인했다.

## [API 계약] FastAPI → Transaction Service → MySQL 전체 흐름 연결

상품·창고·재고·Movement 조회와 입출고 API를 연결하고 재고 부족은 HTTP `409 Conflict`로 정의했다.

`api-contract-v1.md`를 먼저 공유 가능한 계약으로 만들고 Swagger/curl/통합 테스트로 실제 DB 값을 확인했다.

## [문제 발견] Core Schema만으로는 공급·발주·입고 업무를 설명할 수 없었음

v1은 현재재고와 차감에는 충분했지만 Supplier, Purchase Order, Receipt가 없었다.

한때 최신 Inventory Snapshot 뒤에 몇 건의 가상 PO/Receipt만 붙이는 방안을 검토했지만, **5년 Sales/Returns와 조달 이력이 단절되는 문제** 때문에 비채택했다.

다음 날부터 단순 Schema 확장보다 “TPC-DS 원천에서 어디까지 복구하고 어디부터 Business Policy로 만들어야 하는가”를 먼저 조사하기로 했다.

---

# 2026-10-20 화요일 — 5년 Historical Reconstruction과 Line-Level Ledger 재작성

## [데이터 원칙] Original과 복구·보완·정책을 Provenance로 분리

원천 Generator와 컬럼 관계를 확인한 뒤 값을 다음 네 계층으로 구분했다.

```text
ORIGINAL
EXACT_RECOVERY
DETERMINISTIC_ENRICHMENT
BUSINESS_POLICY
```

Sales/Returns 결측은 원본 관계로 정확히 복구 가능한 값과 그렇지 않은 값을 분리했고, 원래 정상값은 수정하지 않았다. Return Warehouse도 단순히 Sale Warehouse와 같다고 가정하지 않고 정책 적용 여부를 구분했다.

## [구현] Canonical Sales/Returns와 조달 Master 구성

현재 상품 102,000개를 기준으로 Sales/Returns Row Count를 보존한 Canonical Layer를 만들었다.

Manufacturer 정보를 Supplier 기반으로 활용하고 Fallback 1개를 더해 **Supplier 1,001개**, Product-Supplier 102,000건을 구성했다. 조달원가는 원본 Wholesale 관련 값과 deterministic rule을 사용했다.

전체 `102,000 products × 15 warehouses = 1,530,000 pair`의 Demand Profile과 Replenishment Policy를 생성했다.

## [폐기] 최신 Snapshot 이후만 조달 Simulation하는 축소안

처리비용 때문에 “과거 5년은 Sales/Returns만 두고 최신 Inventory부터 PO/Receipt를 생성”하는 방안도 검토했다.

하지만 5년 업무 흐름이 끊기므로 폐기하고, 과거 Demand와 재고를 이용해 **전체 기간의 PO → Receipt → PURCHASE_IN**을 재구성하기로 했다.

최종 조달 규모는 PO 24,045,776건, PO Line/Receipt Line 각각 104,694,529건 수준까지 확장됐다.

## [첫 시도] 집계 Ledger로 수량 정합성은 맞췄지만 거래행 Lineage가 부족했음

초기 Reconstruction에서는 수량·재고 보존을 중심으로 집계 Grain의 Movement를 구성했다. Ending Inventory와 음수재고는 맞았지만 모든 Sales/Return 원천행을 개별 Movement까지 추적할 수 있는 구조는 아니었다.

이 상태를 완료라고 보기 어렵다는 문제를 확인했다.

## [수정] 집계 Ledger를 폐기하고 원천 Transaction Line 단위 v2로 재작성

최종 Ledger는 다음을 1:1로 만들었다.

```text
Catalog/Web Sales Line   → OUT
Catalog/Web Return Line  → RETURN_IN
Receipt Line             → PURCHASE_IN
```

최종 Stock Movement:

```text
OPENING_BALANCE    1,530,000
RETURN_IN         21,598,450
PURCHASE_IN      104,694,529
OUT              215,998,302
Total            343,821,281
```

Ledger 기반 Inventory 1,530,000건에서 Negative Inventory 0, Generator↔Ledger mismatch 0, Ending Inventory **231,737,817**을 확인했다.

## [품질 체계] Data Freeze v1과 Validation Registry 도입

검증할 때마다 항목을 추가하면 일정이 끝없이 늘어날 수 있어 Freeze Gate를 만들었다.

Registry에는 약 **187개 Check 후보**를 정의했지만, 이는 187개를 모두 실행해 PASS했다는 뜻이 아니었다. 당시 구현·대기·수동검토 상태를 별도로 관리했다.

같은 수억 행 Table을 Check마다 다시 Full Scan하지 않고 가능한 검증을 한 Scan/CTE로 묶는 원칙도 세웠다.

## [Architecture] Full History와 MySQL Serving Layer를 분리

```text
Full Historical Detail
→ Parquet / HDFS / Spark

Operational / Serving
→ MySQL
```

로 역할을 나눴다. MySQL은 목표 1~3GB, 최대 5GB 이내의 Serving 계층으로 잡았다.

Schema v2는 이 시점에 약 21~22개 후보였을 뿐 **Draft**였고, Data Freeze 결과를 보고 최종 테이블 수를 결정하기로 했다. 팀 역할 분담에 따라 Hadoop/Spark Cluster 실행과 Data / DB의 Frozen Data·계약·검증 범위를 분리했다.

---

# 2026-10-21 수요일 — Data Freeze 완료, Schema v2 확정과 Product Master 재보정

## [검증 문제] Registry에 정의만 있고 SQL이 없는 Placeholder가 존재

일부 Check가 `PENDING_IMPLEMENTATION` 상태라는 것을 확인했다.

“Check ID가 있다”와 “실제 검증 Evidence가 있다”를 구분하고, 기존 실행 결과로 입증 가능한 항목은 재사용하며 실제 Blocker만 닫기로 했다.

Provenance Deep Validation에서 Original/Recovery/Enrichment/Policy 불일치가 0임을 확인한 뒤 Freeze를 승인했다.

## [Data Freeze 완료] 생성 로직을 잠그고 Frozen Dataset을 이후 작업의 기준으로 사용

최종 핵심 결과:

```text
Products               102,000
Warehouses                   15
Inventory             1,530,000
Stock Movements     343,821,281
Purchase Orders      24,045,776
PO / Receipt Lines  104,694,529
Ending Inventory    231,737,817
Negative Inventory            0
Ledger mismatch               0
```

이후 같은 Historical Data를 계속 재생성하지 않고 Schema/MySQL/API/Hadoop 인계 작업으로 넘어갔다.

## [Schema v2] 21~22개 Draft를 실제 Serving 업무 기준 15개 Core Table로 축소

전체 Historical Model을 그대로 MySQL에 복제하지 않고 Master, Inventory, Sales/Returns, Procurement/Receipt의 **15개 핵심 Table**로 좁혔다.

Full Frozen Inventory는 `102,000×15 = 1,530,000`이지만, 팀 통합용 실제 MySQL Serving DB에는 같은 Schema를 사용하는 **1,000상품×15창고 = 15,000 Inventory**의 연결된 Subset을 적재했다.

즉 Full Data와 실제 Service DB의 행 수를 같은 것으로 기록하지 않았다.

## [API v2] 연결된 Serving Subset으로 조회 Surface 확장

각 Table을 무작위 `LIMIT`로 자르지 않고 Product Universe를 중심으로 Supplier·Inventory·Sales·Returns·PO·Receipt·Movement가 연결된 Subset을 만들었다.

Schema v2 조회 API 5종의 신규 테스트 **26 passed**, 이후 전체 DB 테스트도 통과했다. Front/MCP/LLM이 사용할 계약과 MySQL 실제 연결을 확인했다.

## [문제 발견] 구조적으로 PASS한 Product Master가 사람이 보기에는 부족했음

Final Export 확인 중 일부 Product Name/Category/Class가 서비스 화면에 부적합했다.

Data Freeze가 Key·Row Count·Ledger·Provenance를 검증해도 **Semantic Quality까지 자동 보장하지는 않았다.**

## [수정] 전체 Freeze를 다시 열지 않고 Product Master 표현계층만 재구성

102,000개 현재 상품 전체를 감사하고 Product Key를 유지한 채 원본 Category/Class와 stable rule을 이용해 읽을 수 있는 이름을 재구성했다.

실제 브랜드명을 창작하지 않았고 수동 Excel 편집이 아니라 SQL Pipeline으로 고정했다.

수정 후 Products 102,000, Inventory 1,530,000, Product FK Orphan 0과 Movement Key 유지까지 재검증했다.

---

# 2026-10-22 목요일 — Final Handoff, Spark 결과 확인과 Stored Procedure 전략 전환

## [Final Handoff] Frozen Dataset을 검증 가능한 Package로 전달

`final-dataset-manifest.csv`를 기준 계약으로 삼아 Hadoop/Spark 처리 단계에 전달했다.

```text
Dataset              17종
전달 파일            585개
전체 전달 용량       23,655,320,752 bytes
SHA-256              585 / 585 일치
```

같은 장소에서 한 번 전달하는 22GB급 데이터라 Cloud Upload보다 USB 복사를 선택했고, File Count·Byte Count·Hash까지 비교했다.

`hadoop-spark-handoff.md`에는 HDFS 적재 대상, Spark Transform, Row Count, Curated/MySQL 검증 기준을 남겼다.

## [Spark 결과] Local 실행 결과는 확보했지만 Cluster 결과와 구분

현재 확보된 Spark `local[*]` Final Data 검증 결과:

```text
Input                842,440,708 rows / 22.03GB
Load Validation      약 4분 12초
Curated Transform    약 5분 56초
Curated 5종          3,366,000 rows
```

을 확인했다.

본 문서에는 Spark `local[*]` 검증 결과만 기록하며, HDFS/Spark Cluster 결과는 별도 운영·인프라 검증 범위로 구분한다.

## [통합 범위 구분] Full Pipeline과 실제 Service DB는 같은 적재 상태가 아니었음

운영 `sesac-db`는:

```text
products          1,000
inventory        15,000
stock_movements 150,624
```

으로 Serving Subset이었다.

따라서 Analytics Layer와 Serving DB는 목적과 적재 범위가 다르므로 `Final Parquet → Analytics/ETL → Service DB` 각 단계를 별도로 검증해야 한다고 정리했다.

Service DB의 최근 Movement만으로 전체 Inventory를 재구성하지 못하는 문제 역시 Full Freeze 오류가 아니라 **Window 이전 Opening이 빠진 Subset의 한계**로 구분했다.

## [첫 시도] `sp_stock_in`·`sp_stock_out` Write Procedure 구현

두 Procedure에서 Row Lock, 수량 검증, Inventory 변경, Movement 기록, `expected_before`, Rollback까지 정상 동작을 확인했다.

## [폐기] 작동하는 Write Procedure를 운영에서 제거

기존 Python Transaction이 이미 Row Lock·Idempotency·Expected-before·HTTP Error Mapping을 담당하고 있어 Procedure까지 운영하면 **Write Source of Truth가 이중화**되는 문제가 있었다.

따라서 두 Write Procedure를 최종 Asset에서 제거하고 Python Transaction을 단일 쓰기 경로로 유지했다.

대신 Read-only `sp_inventory_replenishment_status`를 채택해 DB-side Logic은 조회에만 사용했다.

## [성능·정리] Serving DB Index 검증 후 Main의 Source of Truth 정리

약 15만 Movement에서 복합 Index 적용 전후 평균이:

```text
19.307 ms → 1.404 ms
약 13.75배 개선
```

으로 나타났다.

동시에 Main에 섞인 v1/MVP/Draft/폐기 Asset을 정리하고 `db/README.md`를 현재 문서 진입점으로 재작성했다.

최종 회귀 테스트는 **173 passed / 21 skipped / 0 failed**, 핵심 API Smoke Test도 PASS했다.

---

# 2026-10-23 금요일 — 수백만 행 성능과 Transaction 장애 복구를 실측하고 마무리

## [대용량 적재] 실제 Frozen Movement 3,484,104행을 MySQL에 Load

전체 343,821,281건의 약 1.01%를 별도 Benchmark DB에 적재했다.

```text
Rows        3,484,104
Load Time   1,748.70 sec = 29.15 min
Data        445.00 MiB
Index        79.64 MiB
Total       524.64 MiB
```

적재 중 관찰된 472MB `.ibd`는 완료 전 값이므로 최종 수치에서 제외했다.

이 결과는 Full History 전체를 MySQL에 넣지 않고 Historical/Serving Layer를 나눈 판단을 다시 뒷받침했다.

## [Index Benchmark] 69.6만행과 348만행에서 같은 조회를 반복 측정

상품·창고별 최근 Movement 20건 조회에 복합 Index를 적용했다.

```text
695,897 rows
83.779 ms → 1.163 ms
약 72배

3,484,104 rows
3,774.328 ms → 0.986 ms
약 3,828배
```

3.48M의 단일 `EXPLAIN ANALYZE` 미적용 실행은 약 4.6초였지만 대표값은 워밍업 후 10회 평균 **3,774.328ms**로 기록했다.

데이터 증가 대비 지연 악화는 Buffer Pool·Cache·Disk 영향도 있으므로 일반적인 선형 법칙으로 해석하지 않았다.

## [동시성 검증] 재고 130에서 OUT 80 두 건 중 한 건만 성공

동시 요청 결과 한 건만 `130 → 50`으로 실행되고 다른 요청은 `STALE_PREVIEW`로 차단됐다.

```text
Inventory 50
Movement 1
Request 1
Negative Inventory 0
```

으로 Overselling 방지를 확인했다.

## [신뢰성 검증] Rollback·Idempotency·재고 부족을 각각 실패 시나리오로 확인

Inventory 변경 뒤 강제 오류를 주입했을 때:

```text
Inventory 130
Movement 0
Request 0
```

으로 전체 Rollback됐다.

같은 `idempotency_key`의 OUT 30을 3회 보내면 `executed → duplicate → duplicate`가 되어 Inventory/Movement/Request가 한 번만 변경됐다.

재고 50에서 OUT 80은 `INSUFFICIENT_STOCK`, HTTP `409`로 거부되고 DB 상태가 변하지 않았다.

## [장애 시나리오] COMMIT 성공 여부를 모르는 경우 자동 재시도하지 않음

```text
before_commit 장애
→ Client unknown / DB 미반영
→ 같은 Key 재요청 시 1회 정상 실행

after_commit 응답 장애
→ Client unknown / DB는 이미 반영
→ 같은 Key 재요청은 duplicate
```

로 검증했다.

두 경우 모두 `retryable=False`로 처리해 오류만 보고 무조건 재실행하지 않고, 같은 멱등 Key로 상태를 확인하는 Recovery 방식을 사용했다.

## [Stored Procedure 검증] Read-only Procedure가 Data를 바꾸지 않음을 확인

`sp_inventory_replenishment_status`에서 `NORMAL`/`REORDER`와 권장 발주량 계산을 확인하고 호출 전후 Inventory·Movement가 동일한 것을 검증했다.

## [Curated 재현] MySQL 적재 후보 5종을 로컬에서 다시 만들되 MySQL 용량은 추정값으로 쓰지 않음

Spark의 Curated 5종을 DuckDB에서 다시 생성한 결과 총 **3,366,000행**이었고 Inventory는 1,530,000행, Ending Inventory 231,737,817, Negative/Mismatch 0으로 맞았다.

로컬 단일 ZSTD Parquet 합계는 **63.12 MiB**였다. Spark `local[*]` 결과의 약 84MB와 차이는 Partition·Compression·파일 Overhead 차이로 볼 수 있으나, **실제 MySQL 적재는 수행하지 않았으므로 MySQL 물리 용량을 실측값처럼 기록하지 않았다.**

## [기술 마감] 새 기능보다 검증 기록과 발표 정리로 전환

Dataset 선정 → Historical Reconstruction → Data Freeze/Handoff → Schema v2/Serving → FastAPI/Transaction → Row Lock/Rollback/Idempotency → Read-only Procedure → 규모별 Index Benchmark까지 실제 근거를 확보했다.

이후에는 새 기술을 추가하지 않고 Decision Log와 발표용 근거를 정리하는 단계로 전환했다.
