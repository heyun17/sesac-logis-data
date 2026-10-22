# Transaction Reliability Validation

## 목적

재고 입출고 경로의 동시성, 원자성, 부족재고 차단, 멱등성 및
COMMIT 결과 불명확 상황을 실제 MySQL에서 재현해 검증한다.

운영 서비스 DB를 오염시키지 않기 위해 별도 테스트 DB
`sesac_tx_benchmark`와 테스트 전용 최소 스키마를 사용했다.

## 환경

- MySQL: 8.4.11
- 실행 형태: Docker
- 테스트 DB: `sesac_tx_benchmark`
- Transaction 구현: `db/scripts/stock_transaction.py`
- Fixture: `db/tests/fixtures/transaction-test-schema.sql`
- 핵심 제어:
  - `SELECT ... FOR UPDATE`
  - `expected_before_quantity`
  - `idempotency_key`
  - Inventory + Stock Movement + Request 동일 Transaction
  - 오류 시 ROLLBACK
  - COMMIT 결과 불명확 시 자동 재실행 금지

---

## 1. 동시 출고 / Overselling 방지

초기 재고 **130**에 서로 다른 멱등 키를 가진 `OUT 80` 요청 두 건을
동시에 시작했다. 두 요청 모두 화면에서 본 예상 재고값 `130`을 전달했다.

실제 결과:

```text
Request A: STALE_PREVIEW
           expected 130, current 50

Request B: executed
           130 -> 50
```

최종 상태:

| 항목 | 결과 |
| --- | ---: |
| 초기 재고 | 130 |
| 동시 요청 | OUT 80 × 2 |
| 최종 재고 | **50** |
| stock_movements | **1** |
| stock_change_requests | **1** |
| Negative Stock | **False** |

먼저 행 잠금을 획득한 요청만 130 → 50으로 반영되었고,
후속 요청은 잠금 해제 후 현재 재고 50을 읽어 `STALE_PREVIEW`로 중단됐다.

따라서 동일 재고 행에 대한 변경이 직렬화되며 Overselling이 발생하지 않았다.

---

## 2. Transaction 중간 실패 / ROLLBACK

Inventory UPDATE 이후 `stock_movements` INSERT 시점에
테스트용 오류(`errno=1213`)를 강제로 발생시켰다.

클라이언트 결과:

```text
DatabaseUnavailableError
execution_state = not_executed
retryable       = True
```

실패 후 상태:

| 항목 | 테스트 전 | 테스트 후 |
| --- | ---: | ---: |
| Inventory | 130 | **130** |
| stock_movements | 0 | **0** |
| stock_change_requests | 0 | **0** |

검증:

```text
inventory_restored  = True
movement_rolled_back = True
request_rolled_back  = True
```

Inventory 변경, Movement 이력, 멱등 요청 레코드가 같은 Transaction에 있으므로
중간 장애 시 부분 반영 없이 전체 ROLLBACK됨을 확인했다.

---

## 3. Idempotency / 중복 요청 방지

초기 재고 **130**에서 동일한 `OUT 30` 요청을
같은 `idempotency_key`로 연속 3회 전달했다.

결과:

```text
Request 1: executed
Request 2: duplicate
Request 3: duplicate
```

세 응답은 모두 같은 `movement_id`를 반환했다.

최종 상태:

| 항목 | 결과 |
| --- | ---: |
| 최종 재고 | **100** |
| stock_movements | **1** |
| stock_change_requests | **1** |

즉 재전송이 발생해도 실제 재고 변경과 Movement 기록은 한 번만 수행된다.

---

## 4. 부족재고 차단

초기 재고 **50**에서 `OUT 80`을 요청했다.

오류:

```text
InsufficientStockError
code        = INSUFFICIENT_STOCK
http_status = 409
message     = 재고가 부족합니다. 현재 50개, 요청 80개
```

최종 상태:

| 항목 | 결과 |
| --- | ---: |
| Inventory | **50** |
| stock_movements | **0** |
| stock_change_requests | **0** |

검증:

```text
stock_unchanged    = True
movement_not_added = True
request_not_added  = True
```

부족재고는 Inventory 변경 전에 차단되고,
동일 Transaction에서 선점했던 Request 레코드도 ROLLBACK된다.

---

## 5. COMMIT 결과 불명확 / Commit Uncertainty

DB 연결 장애가 COMMIT 경계에서 발생할 때
클라이언트가 성공/실패를 임의로 단정하지 않는지 검증했다.

### 5.1 COMMIT 호출 직전 장애

DB COMMIT이 실제 수행되기 전에 연결 오류를 강제로 발생시켰다.

클라이언트:

```text
DatabaseUnavailableError
execution_state = unknown
retryable       = False
```

오류 직후 DB:

```text
quantity  = 130
movements = 0
requests  = 0
```

동일 멱등 키로 다시 확인성 요청을 보낸 결과:

```text
status = executed
130 -> 100
```

최종 상태는 `(100, 1, 1)`이다.

### 5.2 DB COMMIT 직후 응답 장애

DB 내부 COMMIT은 성공했지만 클라이언트가 성공 응답을 받기 전에
연결 오류가 발생한 상황을 강제로 재현했다.

클라이언트:

```text
DatabaseUnavailableError
execution_state = unknown
retryable       = False
```

오류 직후 DB:

```text
quantity  = 100
movements = 1
requests  = 1
```

동일 멱등 키로 다시 확인성 요청을 보낸 결과:

```text
status = duplicate
movement_id = 기존 Movement
```

최종 상태는 동일하게 `(100, 1, 1)`이며 추가 차감은 발생하지 않았다.

### 해석

COMMIT 요청 이후의 연결 오류는 클라이언트만으로 실제 DB 반영 여부를 알 수 없다.
따라서 구현은 두 경우 모두:

```text
execution_state = unknown
retryable       = False
```

로 반환해 **애플리케이션의 자동 재실행을 금지**한다.

이후 동일한 멱등 키를 사용하는 확인성 재요청에서는
DB가 미반영 상태라면 실행되고, 이미 반영됐다면 기존 결과를 `duplicate`로 반환한다.

---

## 최종 결과

| 검증 항목 | 결과 |
| --- | --- |
| Row Lock / 동시성 직렬화 | PASS |
| Overselling 방지 | PASS |
| STALE_PREVIEW 차단 | PASS |
| 중간 장애 ROLLBACK | PASS |
| Idempotency | PASS |
| 부족재고 HTTP 409 | PASS |
| COMMIT 직전 장애 | PASS |
| COMMIT 직후 응답 장애 | PASS |
| 중복 차감 방지 | PASS |

자동 회귀 테스트는 별도로 `db/tests/test_transactions.py`에서
동일 계약을 지속 검증한다.
