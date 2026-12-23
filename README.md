# SESAC LOGIS: 데이터·MySQL

TPC-DS SF100 원천 데이터로 5년 치 물류 이력을 재구성하고, 서비스용 MySQL 데이터베이스까지 만든 기록입니다.

> **이 저장소의 범위**
> SESAC LOGIS는 SeSAC 과정에서 4명이 함께 만든 물류·재고 관리 시스템입니다(2026.10.15~10.23).
> 팀 저장소가 비공개라, 제가 맡은 **데이터 가공과 MySQL** 중 혼자 작성한 파일만 커밋 기록과 함께 옮겼습니다.
> 팀원과 함께 작성한 API·입출고 트랜잭션 코드와 프론트엔드, MCP, LLM, Spark 코드는 들어 있지 않습니다. 트랜잭션은 제가 정리한 검증 기록만 있습니다.

## 결과

| 항목 | 결과 | 근거 |
|---|---|---|
| 재고 이동 원장 | 343,821,281행 | [데이터 재구성](db/docs/data-reconstruction.md) |
| 상품×창고 재고 | 1,530,000건, 음수 재고 0건 | [데이터 재구성](db/docs/data-reconstruction.md) |
| 생성기와 원장의 기말 재고 비교 | 1,530,000건 중 불일치 0건 | [검증 설명](db/validation/README.md) |
| 전달 데이터 | 17종, Parquet 585개, 약 23.7GB, SHA-256 전부 일치 | [Data Freeze 명세](db/docs/data-freeze-v1-spec.md) |
| 최근 이동 이력 조회, 348만 행 표본 | 평균 3,774.328ms → 0.986ms | [성능 검증](db/docs/mysql-performance-validation.md) |
| 같은 조회, 서비스용 DB 15만 행 | 평균 19.307ms → 1.404ms | [성능 검증](db/docs/mysql-performance-validation.md) |
| 동시 출고, 롤백, 중복 요청, 커밋 장애 시험 | 9개 항목 모두 통과 | [트랜잭션 검증](db/docs/transaction-reliability-validation.md) |

## 데이터 흐름

```mermaid
flowchart LR
    A[TPC-DS SF100] --> B[DuckDB<br>판매·반품 정리]
    B --> C[발주·입고 이력<br>역산]
    C --> D[재고 이동 원장<br>3.44억 행]
    D --> E[검증 후 고정<br>Parquet 17종]
    E --> F[HDFS·Spark<br>팀원 담당]
    E --> G[서비스용 부분집합]
    G --> H[MySQL 8.4<br>15개 테이블]
```

## 주요 판단

**1. 실제 데이터인 Favorita 대신 TPC-DS를 골랐습니다.**
처음에는 판매 데이터가 풍부한 Favorita를 골랐습니다. 하지만 현재 재고, 창고, 입고 이력이 없어 핵심 데이터를 대부분 지어내야 했습니다. 그래서 합성 데이터임을 밝히고, 재고 구조가 이미 있는 TPC-DS로 바꿨습니다. → [선정 기록](db/docs/dataset-selection.md)

**2. 없는 데이터만 만들고, 만든 값에는 출처를 남겼습니다.**
5년 치 판매·반품은 보존하고, 원천에 없는 공급사·발주·입고만 규칙으로 재구성했습니다. 값마다 원본, 복구, 보완, 업무 정책 중 무엇인지 기록했습니다. → [데이터 재구성](db/docs/data-reconstruction.md)

**3. 날짜를 모두 돌지 않고, 판매나 반품이 있는 날만 계산했습니다.**
상품×창고별로 매일을 돌면 약 29억 번 반복해야 합니다. 이벤트가 있는 날짜만 처리해 전체 생성을 87.8초에 마쳤습니다. → [생성 코드](db/etl/generate_procurement_backfill_full_v2.py)

**4. 쓰기 프로시저는 만들어 검증했지만 운영에서는 뺐습니다.**
입출고 프로시저는 롤백과 동시 출고 시험을 통과했습니다. 하지만 API의 중복 요청 방지와 예상 재고 확인을 건너뛰는 길이 생겨, 조회용 프로시저만 운영 대상으로 남겼습니다. → [검증 기록](db/docs/stored-procedure-validation.md)

## 폴더

| 위치 | 내용 |
|---|---|
| [`db/docs`](db/docs) | [날짜별 결정 기록](db/docs/data-db-decision-log.md), 데이터셋 선정, 재구성 방식, ERD, 성능·트랜잭션·프로시저 검증 |
| [`db/etl`](db/etl) | 상품 마스터, 판매·반품 정리, 발주·입고 생성, Parquet 내보내기 |
| [`db/validation`](db/validation) | 원장, 계보, 시간 순서, 발주 정책 재계산 검증 |
| [`db/schema`](db/schema) | MySQL 스키마(15개 테이블), 조회용 프로시저 |
| [`db/scripts`](db/scripts) | 서비스용 부분집합 생성, MySQL 적재, 프로시저 설치 |
| [`db/sql`](db/sql) | 최종 서비스 DB 검증 SQL |
| [`db/sample`](db/sample) | 개발용 샘플 데이터(상품 100개, 창고 15개) |

## 실행할 때

- 원천 데이터(약 28.6GB)와 중간 결과는 용량이 커서 넣지 않았습니다.
- 스크립트의 `D:\logistics-data\...` 경로는 실행 환경에 맞게 바꿔야 합니다.
- MySQL 접속 정보는 환경변수 `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD`, `DB_NAME`에서 읽습니다.

```bash
pip install -r requirements.txt
python db/scripts/load_serving_subset_v2_mysql.py
python -m db.scripts.install_read_procedures
```

## 데이터 출처

샘플을 포함한 모든 데이터는 TPC-DS로 만든 합성 데이터이며 실제 기업이나 고객 정보가 아닙니다. 여기 적힌 수치는 이 프로젝트에서 잰 값으로, TPC의 공식 벤치마크 결과가 아닙니다.
