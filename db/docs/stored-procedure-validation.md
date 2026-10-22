# Stored Procedure Validation

## 운영 적용 상태 — 2026-10-22

### 운영 적용

`sp_inventory_replenishment_status`

- 유형: **READ ONLY**
- `products`, `warehouses`, `inventory`, `replenishment_policies`, `suppliers`를 조회한다.
- 현재 재고와 보충정책을 결합해 `NORMAL`, `REORDER`, `CRITICAL`, `NO_POLICY` 상태를 계산한다.
- 재주문이 필요한 경우 목표재고와 최소발주량을 기준으로 `recommended_order_qty`를 계산한다.
- `INSERT`, `UPDATE`, `DELETE`를 수행하지 않는다.
- 운영 재고 API의 멱등성 및 예상재고 검증 경로를 우회하지 않는다.

### 운영 미적용 Prototype

`sp_stock_in`, `sp_stock_out`

- 로컬 Schema v2에서 Transaction, `SELECT ... FOR UPDATE`, ROLLBACK, 부족재고 차단, 동시 출고를 검증했다.
- 두 Procedure는 `inventory`와 `stock_movements`를 직접 변경한다.
- 운영 환경에서는 재고 API가 `stock_change_requests` 멱등성 및 `expected_before_quantity` 검증을 담당하므로, 별도의 DB 직접 쓰기 경로를 만들지 않기 위해 운영 적용 대상에서 제외했다.
- 실행 가능한 SQL 및 설치 스크립트는 운영 브랜치에서 제거하되 아래 검증 결과는 기술 검증 기록으로 보존한다.


검증 대상:

- `sp_stock_in`
- `sp_stock_out`
- MySQL 8.4 / Schema v2
- `inventory` + `stock_movements` 원자적 변경

## 구현 범위

두 Stored Procedure는 다음 구간을 DB 계층에서 처리한다.

1. 입력값 검증
2. `START TRANSACTION`
3. `SELECT ... FOR UPDATE` 재고 행 잠금
4. 현재 재고 및 `expected_before` 검증
5. 입고/출고 수량 검증
6. `inventory` 변경
7. `stock_movements` 이력 기록
8. `COMMIT`
9. SQL 예외 발생 시 `ROLLBACK`

Schema v2에서 수동 입출고는 실제 ledger에 `movement_type='ADJUST'`로 기록한다.
API/호출 관점의 요청 방향은 IN/OUT으로 유지한다.

## 실제 검증 결과

### 정상 출고

- 초기 재고: 130
- `sp_stock_out(1)` 실행
- 결과: 130 → 129
- ledger: `ADJUST`, `quantity_delta=-1`
- 정상 처리 확인

### 정상 입고

- 초기 재고: 130
- `sp_stock_in(1)` 실행
- 결과: 130 → 131
- ledger: `ADJUST`, `quantity_delta=+1`
- 정상 처리 확인
- 후속 출고로 재고 130 복구

### STALE_PREVIEW

고의로 실제 재고와 다른 `expected_before`를 전달했다.

결과:

- `STALE_PREVIEW` 발생
- 재고: 130 → 130
- movement 추가 없음

### INSUFFICIENT_STOCK

재고 130에서 131개 출고를 요청했다.

결과:

- `INSUFFICIENT_STOCK` 발생
- 재고: 130 → 130
- movement 추가 없음

### UPDATE 이후 강제 오류 / ROLLBACK

테스트 전용 Procedure에서:

1. 재고 UPDATE 수행
2. UPDATE 직후 강제 SQL 오류 발생
3. EXIT HANDLER의 ROLLBACK 수행

결과:

- 오류 발생 전 재고: 130
- UPDATE 후 오류 발생
- 최종 재고: 130
- `ROLLBACK SUCCESS = True`

따라서 트랜잭션 중간 실패 시 재고 변경이 원복됨을 확인했다.

### 동시 출고 경쟁

동일 재고 130개에 대해 두 세션이 동시에:

- 출고 수량: 80
- `expected_before=130`

으로 `sp_stock_out`을 호출했다.

결과:

- 요청 A: 성공, 130 → 50
- 요청 B: `STALE_PREVIEW`
- 성공 요청 수: 1
- 두 요청이 모두 성공하여 음수 재고가 되는 현상 없음
- 테스트 후 `sp_stock_in(80)`으로 재고 130 복구

`SELECT ... FOR UPDATE`에 의해 동일 재고 행에 대한 동시 변경이 직렬화됨을 확인했다.

## 최종 상태

- 정상 IN: PASS
- 정상 OUT: PASS
- STALE_PREVIEW: PASS
- INSUFFICIENT_STOCK: PASS
- SQL 오류 후 ROLLBACK: PASS
- 동시 출고 제어: PASS
- 테스트 종료 후 재고 원상복구: PASS

## 운영용 Procedure 설치

운영 후보인 READ ONLY Procedure만 다음 명령으로 설치한다.

`python -m db.scripts.install_read_procedures`

`sp_stock_in`, `sp_stock_out`은 운영 설치 대상이 아니다.


---

## 2026-10-23 운영 READ ONLY Procedure 실측

운영 적용 대상인 `sp_inventory_replenishment_status`를 실제 `sesac-db`에서 다시 호출해
Procedure 속성, 상태 계산, 권장 발주량, 데이터 불변성을 검증했다.

### Procedure 속성

```text
ROUTINE_NAME    sp_inventory_replenishment_status
SQL_DATA_ACCESS READS SQL DATA
SECURITY_TYPE   INVOKER
```

### 현재 Serving DB 상태 분포

| 상태 | Row Count |
| --- | ---: |
| REORDER | 30 |
| NORMAL | 14,970 |

현재 Serving Subset에는 `CRITICAL`, `NO_POLICY` 대표 행이 존재하지 않아
이번 실측에서는 `REORDER`, `NORMAL`만 실제 데이터로 호출했다.
Procedure 정의 자체는 네 상태를 모두 처리한다.

### REORDER 대표 호출

- Product: 26
- Warehouse: 8
- Quantity on Hand: 62
- Safety Stock: 48
- Reorder Point: 62
- Target Stock: 110
- Minimum Order: 24
- 결과 상태: **REORDER**
- Recommended Order Qty: **48**

계산:

```text
target_stock_qty - quantity_on_hand
= 110 - 62
= 48

GREATEST(min_order_qty=24, 48)
= 48
```

### NORMAL 대표 호출

- Product: 1
- Warehouse: 1
- Quantity on Hand: 130
- Reorder Point: 69
- 결과 상태: **NORMAL**
- Recommended Order Qty: **0**

### READ ONLY 불변성 검증

Procedure 호출 전:

```text
inventory rows   15,000
inventory sum    2,382,182
stock_movements  150,624
```

Procedure 호출 후:

```text
inventory rows   15,000
inventory sum    2,382,182
stock_movements  150,624
```

검증 결과:

- Inventory Row Count unchanged: **PASS**
- Inventory Quantity Sum unchanged: **PASS**
- Stock Movement Count unchanged: **PASS**

따라서 운영 Procedure가 조회·계산만 수행하고
재고 및 Movement Ledger를 변경하지 않는 것을 실제 Serving DB에서 확인했다.
