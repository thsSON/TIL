# 🚨 장애 복구 훈련 절차서 (DR Drill)

> 직접 실행하는 실습입니다. 약 30분 걸립니다.
> 📅 Phase 1(백업) + Phase 2(모니터링) **통합 훈련**입니다. 장애를 **모니터링 알림으로 탐지**하는 것부터 복구까지 전체 RTO를 잽니다.
> 끝나면 [장애 보고서 템플릿](../../docs/incident_report_template.md)을 복사해 `docs/reports/`에 결과를 남기세요.

## 1. 목표 수준 (RPO / RTO)

| 용어 | 뜻 | 이 시스템의 목표 | 근거 |
|---|---|---|---|
| **RPO** (Recovery Point Objective) | 장애 시 **최대 얼마만큼의 데이터를 잃어도 되는가** | **24시간** | 매일 02:00 하루 한 번 백업. 다음 백업 직전에 장애가 나면 최대 24시간치 데이터를 잃음 |
| **RTO** (Recovery Time Objective) | 장애 발생부터 **서비스 복구까지 걸려도 되는 시간** | **30분** (DB 1개) | 탐지·판단·복구·검증을 모두 포함한 시간 |

- RPO를 줄이려면 백업 주기를 줄이거나 binlog로 특정 시점까지 복구(PITR)해야 합니다. 이 방법은 Phase 1 심화 과제로 남겨 두었습니다.
- RTO에서 실제 `restore.sh` 실행 시간은 몇 초입니다(샘플 데이터 기준). 대부분은 **사람이 알아채고 판단하는 시간**입니다. 이번 훈련에서 그 시간을 직접 재 봅니다.

## 2. 훈련 A: 실수로 운영 DB 삭제 → 로컬 백업으로 복구

Ubuntu 터미널에서 진행합니다. 각 단계의 시각을 메모해 두세요(`date +%T`).

### 0) 준비

터미널을 **두 개** 엽니다. 하나는 작업용, 하나는 알림 확인용입니다.

```bash
# [터미널 2] 알림 수신 화면 (훈련 내내 켜 둠)
docker logs -f --since 1m mon-alert-sink
```

브라우저에서 Grafana 대시보드(http://localhost:3000)도 열어 두세요. 비밀번호는 `monitoring/.env`의 `GRAFANA_ADMIN_PASSWORD`입니다.

```bash
# [터미널 1] 작업용
cd /mnt/c/Dev/TIL-main/TIL-main/SystemOps_Practice/db_backup_script
docker compose up -d --wait
(cd ../monitoring && docker compose up -d --wait)

./backup.sh                                  # 훈련 시작 전 백업 (평소에는 새벽 2시 백업이 이 역할)
cat /var/backups/mysql/backup_status         # last_result=SUCCESS 확인
```

### 1) 백업 이후에 데이터가 더 들어옴 (RPO 체감용)

```bash
mysql --defaults-file=~/.my-restore.cnf -e "INSERT INTO shop.orders (customer_id, amount) VALUES (2, 77777.00)"
mysql --defaults-file=~/.my-restore.cnf -e "SELECT COUNT(*) FROM shop.orders"     # 5건
```

### 2) 장애 발생: 운영자가 실수로 DB 삭제 ⏱ **[T0] 시각 기록**

```bash
date +%T
mysql --defaults-file=~/.my-restore.cnf -e "DROP DATABASE shop"
```

### 3) 장애 탐지 ⏱ **[T1] 알림이 온 시각 기록**

**아무것도 하지 말고 [터미널 2]를 지켜보세요.** 1~2분 안에 다음 알림이 와야 합니다.

```
[FIRING  ] DatabaseCheckFailed: 서비스 점검 쿼리 실패: shop
```

- MySQL 서버는 살아 있으므로 `MySQLDown`은 울리지 **않습니다.** 서비스 점검 쿼리(`db_health_exporter.sh`, 1분마다)가 실패해서 탐지됩니다.
- Grafana 맨 아래 "현재 발생 중인 알림" 표에도 나타납니다.
- 알림을 받은 뒤 직접 원인을 확인합니다.

```bash
mysql --defaults-file=~/.my.cnf -e "SELECT COUNT(*) FROM shop.orders"
# ERROR 1049 (42000): Unknown database 'shop'  → DB가 사라졌음을 확인
```

**판단할 것:** 가장 최근 백업은 무엇이고, 언제 만들어졌으며, 검증은 됐는가?

```bash
ls -lt /var/backups/mysql/daily/shop_* | head -3
cat /var/backups/mysql/restore_status        # 마지막 복원 테스트 결과
```

### 4) 복구 실행 ⏱ **[T2] 시작 시각 기록**

```bash
./restore.sh -d shop
# 확인 질문에 shop 입력
```

출력에서 **단계별 소요 시간**을 확인하세요.

### 5) 검증 ⏱ **[T3] 완료 시각 기록**

[터미널 2]에 `[RESOLVED] DatabaseCheckFailed` 알림이 오면 모니터링 관점에서도 복구된 것입니다(1~2분 걸림). 데이터도 직접 확인합니다.

```bash
mysql --defaults-file=~/.my.cnf -e "SELECT COUNT(*) FROM shop.customers; SELECT COUNT(*) FROM shop.orders; SHOW PROCEDURE STATUS WHERE Db='shop'\G" | grep -E "COUNT|Name"
```

- customers 3건, orders **4건**이어야 합니다. 1)에서 넣은 77,777원 주문은 **사라졌습니다.** 백업 이후 데이터라서 그렇고, 이것이 RPO입니다.
- 프로시저 `customer_total`도 복구되어 있어야 합니다.

### 6) 결과 계산

| 항목 | 계산 |
|---|---|
| 탐지 시간 | T1 − T0 (알림이 오기까지) |
| 판단 시간 | T2 − T1 |
| 복구 + 검증 시간 | T3 − T2 |
| **실측 RTO** | **T3 − T0** (목표 30분 이내인가?) |
| **실측 데이터 손실** | 백업 시각 ~ 장애 시각 사이의 데이터 (이번 훈련: 주문 1건) |

## 3. 훈련 B (선택): 백업 디스크까지 유실 → 원격 백업으로 복구

로컬 백업 디스크가 고장 난 상황입니다. 실제로 지우지 않고 다른 곳으로 옮겨서 흉내 냅니다.

```bash
./offsite.sh                                             # 원격으로 최신 백업 전송
mysql --defaults-file=~/.my-restore.cnf -e "DROP DATABASE shop"
mv /var/backups/mysql/daily /var/backups/mysql/daily.hidden   # 로컬 백업 디스크 유실 흉내

./restore.sh -d shop          # → "로컬에서 shop 백업을 찾지 못했습니다" (weekly에 남아 있으면 그걸 씀)
./restore.sh -d shop -o       # 원격 백업 서버에서 가져와 복구

mv /var/backups/mysql/daily.hidden /var/backups/mysql/daily   # 원상 복구
```

> 일요일에는 주간 보관본(`weekly/`)이 있어서 첫 번째 명령도 성공할 수 있습니다. 그것도 "보관 계층이 여러 개라 버틴 것"이니 결과에 그대로 적으세요.

## 4. 훈련 후 스스로 답해 볼 질문

1. 복구 전에 `restore.sh`가 `pre_restore/`에 백업을 남긴 이유는? 이번 훈련에서 그 파일이 생겼나? 생기지 않았다면 왜?
2. 77,777원 주문을 살리려면 어떤 방법이 필요한가? (힌트: binlog)
3. `DROP DATABASE`를 실행할 수 있는 계정은 누구였고, 이를 막으려면 어떻게 해야 하나?
4. 로컬 백업과 원격 백업이 모두 있는데도 운영 서버가 랜섬웨어에 걸리면 원격 백업이 안전한 이유는?
5. 실측 RTO 가운데 가장 오래 걸린 단계는? 그 시간을 줄이려면?
