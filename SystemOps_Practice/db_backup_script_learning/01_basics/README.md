# 1단계: 리눅스 기초 — `backup.sh`를 읽기 위해 필요한 것만

> 목표: `backup.sh`에 나오는 리눅스 명령어와 개념을 보고 **"이게 뭘 하는지, 왜 필요한지"** 말할 수 있다.
> 범위: 일반적인 리눅스 명령어 전체가 아니라, **이 프로젝트에 실제로 쓰인 것**만 다룹니다.

## 체크리스트

- [x] 리눅스/Unix 기본 명령어 (`ls`, `cd`, `cat`, `mkdir`, `rm` 등)
- [ ] 1. 파일 권한과 `umask`
- [ ] 2. 표준 입출력과 리다이렉션
- [ ] 3. 종료 코드와 파이프
- [ ] 4. 텍스트 처리: `grep`, `sed`, `awk`, `find`, `sort`
- [ ] 5. 압축과 체크섬: `gzip`, `sha256sum`
- [ ] 6. 파일시스템: `mv`의 원자성, 하드 링크
- [ ] 7. 프로세스: PID, `kill -0`, `ps`로 보이는 정보
- [ ] 확인 문제 풀기

## 실습 준비

```bash
mkdir -p ~/lab01 && cd ~/lab01
```

다 끝나면 `rm -rf ~/lab01`로 지우면 됩니다.

---

## 1. 파일 권한과 `umask`

### 개념

`ls -l`의 맨 앞 10글자가 권한입니다.

```
-rw-------   1 dev dev  60 Dec 20 02:00 shop_20261220_020000.sql.gz
│└┬┘└┬┘└┬┘
│ │  │  └── 그 외(other): ---  → 아무 권한 없음
│ │  └───── 그룹(group):  ---  → 아무 권한 없음
│ └──────── 소유자(user): rw-  → 읽기·쓰기
└────────── 종류: - 파일, d 디렉토리, l 심볼릭 링크
```

숫자로는 r=4, w=2, x=1을 더합니다. `rw-` = 6, `r--` = 4, `rwx` = 7.

| 숫자 | 의미 | 프로젝트에서 |
|---|---|---|
| `600` | 소유자만 읽기·쓰기 | 접속 정보 파일 `~/.my.cnf`, `backup.conf`, 백업 파일 |
| `400` | 소유자만 읽기 | 접속 정보 파일 (허용) |
| `700` | 소유자만 읽기·쓰기·들어가기 | 백업 폴더 `$BACKUP_ROOT` |

**`umask`** 는 "새로 만드는 파일에서 **뺄** 권한"입니다.
- 파일 기본값 666, 디렉토리 기본값 777에서 umask를 뺍니다.
- 보통 기본 umask는 `0022` → 파일 `644`(다른 사람도 읽기 가능), 디렉토리 `755`
- `umask 077` → 파일 `600`, 디렉토리 `700` (나만 접근)

### 프로젝트에서

- [`backup.sh` 20줄](../../db_backup_script/backup.sh#L20): `umask 077`
  → 백업 파일 안에는 **DB의 모든 데이터(고객 정보 등)** 가 들어 있습니다. 스크립트가 만드는 모든 파일이 처음부터 `600`이 되게 해서, 다른 계정이 백업 파일을 읽지 못하게 합니다.
  만든 뒤에 `chmod` 하는 방식은 "만들어진 순간 ~ chmod 사이"에 잠깐 열려 있는 틈이 생기지만, umask는 그 틈이 없습니다.
- [`backup.sh` 255줄](../../db_backup_script/backup.sh#L255): `stat -c '%a'`로 접속 정보 파일의 권한을 숫자로 읽어서 `600`/`400`이 아니면 경고합니다.

### 실습

```bash
umask                       # 현재 값 확인 (보통 0022)
touch a && ls -l a          # -rw-r--r--  (644)

( umask 077; touch b; mkdir d )    # 괄호 = 서브셸. 안에서 바꾼 umask는 밖에 영향 없음
ls -ld b d                  # -rw------- b,  drwx------ d
stat -c '%a %n' a b         # 644 a / 600 b
```

**🔨 망가뜨리기:** `chmod 644 b` 한 뒤 `stat -c '%a' b`를 다시 보세요. `backup.sh`는 `~/.my.cnf`가 이 상태면 경고를 남깁니다.

---

## 2. 표준 입출력과 리다이렉션

### 개념

모든 프로그램은 통로 3개를 가지고 시작합니다.

| 번호 | 이름 | 기본 연결 | 용도 |
|:---:|---|---|---|
| 0 | stdin (표준 입력) | 키보드 | 입력 |
| 1 | stdout (표준 출력) | 화면 | 정상 출력 |
| 2 | stderr (표준 에러) | 화면 | 오류·경고 메시지 |

| 문법 | 뜻 |
|---|---|
| `> 파일` | stdout을 파일로 (덮어쓰기) |
| `>> 파일` | stdout을 파일 끝에 추가 |
| `2> 파일` | stderr를 파일로 |
| `2>&1` | stderr를 "지금 stdout이 가는 곳"으로 |
| `2>/dev/null` | stderr를 버림 (`/dev/null`은 쓰면 사라지는 특수 파일) |
| `< 파일` | 파일을 stdin으로 |

⚠️ **순서가 중요합니다.** `2>&1`은 "그 시점의" stdout 위치를 복사합니다.

```bash
cmd > log 2>&1    # ① stdout→log  ② stderr→(stdout이 가는 곳=log)   → 둘 다 log ✅
cmd 2>&1 > log    # ① stderr→(지금 stdout=화면)  ② stdout→log       → 에러는 화면 ❌
```

### 프로젝트에서

- [crontab](../../db_backup_script/cron/mysql-backup.crontab): `$APP/backup.sh >> /var/backups/mysql/logs/cron.log 2>&1`
  → cron은 화면이 없으므로, 출력과 에러를 **모두** 로그 파일에 추가로 남깁니다. 순서를 바꾸면 에러가 사라집니다.
- [`backup.sh` 339줄](../../db_backup_script/backup.sh#L339): `mysqldump ... 2> "$err_file" | gzip -c > "$tmp"`
  → stdout(덤프 내용)은 gzip으로, stderr(에러 메시지)는 따로 파일에 모읍니다. 섞이면 **에러 메시지가 백업 파일 안에 들어가 버립니다.**
- [`backup.sh` 68~80줄](../../db_backup_script/backup.sh#L68): `log` 함수는 INFO는 stdout으로, WARN·ERROR는 `>&2`(stderr)로 출력합니다.

### 실습

```bash
ls nofile > out1.txt 2>&1;  cat out1.txt     # 에러 메시지가 파일에 들어 있음
ls nofile 2>&1 > out2.txt;  cat out2.txt     # 에러는 화면에 찍히고, 파일은 비어 있음
```

---

## 3. 종료 코드와 파이프

### 개념

모든 명령은 끝날 때 **종료 코드(exit code)** 를 남깁니다. `0` = 성공, `1~255` = 실패. 직전 명령의 종료 코드는 `$?`에 있습니다.

```bash
ls /       ; echo $?     # 0
ls nofile  ; echo $?     # 2 (ls는 "없는 파일"에 2를 돌려줌)
```

`&&`와 `||`는 종료 코드로 분기합니다.

```bash
mkdir x && echo "만들었음"       # 앞이 성공해야 뒤를 실행
mkdir x || echo "이미 있음"       # 앞이 실패해야 뒤를 실행
```

**파이프 `|`** 는 앞 명령의 stdout을 뒤 명령의 stdin으로 연결합니다. 그런데 **파이프 전체의 종료 코드는 기본적으로 마지막 명령의 것**입니다.

```bash
false | true ; echo $?               # 0  ← 앞의 false가 실패했는데 "성공"으로 보임!
set -o pipefail
false | true ; echo $?               # 1  ← 하나라도 실패하면 실패
set +o pipefail                      # 원래대로
false | true ; echo "${PIPESTATUS[@]}"   # 1 0  ← 각 명령의 종료 코드
```

### 프로젝트에서

- [`backup.sh` 19줄](../../db_backup_script/backup.sh#L19): `set -Eeuo pipefail`의 `pipefail`
  → `mysqldump | gzip`에서 **mysqldump가 중간에 죽어도 gzip은 정상 종료**합니다. pipefail이 없으면 반쪽짜리 백업이 "성공"으로 처리됩니다. (나머지 `-E -e -u`는 2단계에서 다룹니다)
- 프로젝트의 종료 코드 규칙 ([README 종료 코드 표](../../db_backup_script/README.md#-종료-코드)): `0` 성공 / `1` 일부 실패 / `2` 설정 오류 / `3` 이미 실행 중.
  → cron이나 모니터링, 테스트 코드가 **종료 코드만 보고** 결과를 판단할 수 있게 숫자마다 의미를 정해 두었습니다.

### 실습

위 예제를 그대로 입력해 보고, `false | true`의 결과가 pipefail 전후로 달라지는 것을 확인하세요.

---

## 4. 텍스트 처리: `grep`, `sed`, `awk`, `find`, `sort`

`backup.sh`에서 실제로 쓰인 형태만 봅니다.

| 코드 | 뜻 | 위치 |
|---|---|---|
| `grep -q -- '-- Dump completed'` | 찾기만 하고 출력 안 함(`-q`), 종료 코드로 결과 판단. `--`는 "여기부터는 옵션 아님" (찾는 문자열이 `-`로 시작하므로 필요) | [320줄](../../db_backup_script/backup.sh#L320) |
| `tail -n 1` | 마지막 1줄 | [320줄](../../db_backup_script/backup.sh#L320) |
| `sed -n 's/^last_success_epoch=//p'` | `-n` 기본 출력 끔, `s/찾기/바꾸기/p` 바뀐 줄만 출력 → **`키=값`에서 값만 꺼내기** | [130줄](../../db_backup_script/backup.sh#L130) |
| `df -Pm 경로 \| awk 'NR == 2 { print $4 }'` | `df` 결과의 2번째 줄(`NR==2`)에서 4번째 칸(`$4`, 여유 공간 MB) | [263줄](../../db_backup_script/backup.sh#L263) |
| `wc -c < 파일` | 바이트 수. `<`로 넘기면 파일 이름 없이 숫자만 나옴 | [313줄](../../db_backup_script/backup.sh#L313) |
| `find 폴더 -maxdepth 1 -type f -name 패턴 \| sort -r` | 그 폴더 바로 아래(`-maxdepth 1`)의 파일만, 이름 역순(=최신순) | [398줄](../../db_backup_script/backup.sh#L398) |

💡 **`sort -r`이 최신순이 되는 이유:** 파일 이름이 `shop_20261220_020000.sql.gz`처럼 `년월일_시분초` 형식이라, **글자 순서 = 시간 순서**입니다. 그래서 파일 수정 시각(mtime)을 보지 않고 이름만으로 정렬할 수 있습니다. 파일 이름 규칙을 정할 때 이것까지 고려한 것입니다.

### 실습

```bash
# 키=값에서 값 꺼내기
printf 'last_result=SUCCESS\nlast_success_epoch=1766160000\n' > status
sed -n 's/^last_success_epoch=//p' status        # 1766160000
sed -n 's/^last_result=//p' status               # SUCCESS

# 디스크 여유 공간 (MB)
df -Pm ~                                          # 전체 표 먼저 보기
df -Pm ~ | awk 'NR == 2 { print $4 }'             # 숫자만

# 이름순 정렬 = 시간순
touch shop_20261218_020000.sql.gz shop_20261220_020000.sql.gz shop_20261219_020000.sql.gz
find . -maxdepth 1 -name 'shop_*.sql.gz' | sort -r    # 20일 → 19일 → 18일
```

**🔨 망가뜨리기:** `df -m ~`(`-P` 없이)도 실행해 보세요. 지금은 같아 보이지만, 장치 이름이 길면 `-P` 없는 `df`는 한 항목을 **두 줄로 나눠** 출력할 수 있어서 `NR == 2`가 엉뚱한 값을 읽게 됩니다. `-P`(POSIX 형식)는 항상 한 줄로 출력합니다.

---

## 5. 압축과 체크섬: `gzip`, `sha256sum`

| 명령 | 뜻 |
|---|---|
| `gzip -c` | 압축해서 stdout으로 (원본 파일 유지, 파이프에 씀) |
| `gzip -t 파일` | 압축 파일이 깨지지 않았는지 검사 (종료 코드로 결과) |
| `gzip -dc 파일` | 압축을 풀어 stdout으로 (파일은 그대로) |
| `sha256sum 파일 > 파일.sha256` | 파일 내용의 "지문" 저장 |
| `sha256sum -c 파일.sha256` | 저장한 지문과 지금 파일이 같은지 확인 |

**gzip 검사와 체크섬은 잡는 것이 다릅니다.**
- `gzip -t`: 압축 형식이 깨졌는지 (예: 파일이 중간에 잘림)
- `sha256sum -c`: 만든 뒤로 **1바이트라도 바뀌었는지** (디스크 오류, 누군가의 변조)
- 둘 다 못 잡는 것: **처음부터 덤프가 불완전했던 경우** → 그래서 `-- Dump completed` 확인이 따로 필요합니다 (4단계에서 자세히)

### 프로젝트에서

- [`backup.sh` 304~324줄 `verify_backup`](../../db_backup_script/backup.sh#L304): ① `gzip -t` ② 최소 크기 ③ `gzip -dc | tail -n 1 | grep -q '-- Dump completed'`
- [`backup.sh` 361줄](../../db_backup_script/backup.sh#L361): `cd daily && sha256sum "$name" > "$name.sha256"`
  → 일부러 폴더에 들어가서 **파일 이름만** 기록합니다. 그래야 나중에 `cd daily && sha256sum -c *.sha256`으로 바로 검증할 수 있습니다. (전체 경로를 기록하면 백업을 다른 곳으로 옮겼을 때 검증이 안 됩니다)

### 실습

```bash
# 가짜 덤프 파일 만들기
printf 'CREATE TABLE t (id int);\n-- Dump completed on 2026-12-20\n' | gzip -c > t.sql.gz
gzip -t t.sql.gz && echo "gzip OK"
gzip -dc t.sql.gz | tail -n 1                     # -- Dump completed on 2026-12-20

# 중간에 잘린 파일
head -c 20 t.sql.gz > cut.gz
gzip -t cut.gz; echo "exit=$?"                    # unexpected end of file, exit=1

# 체크섬
sha256sum t.sql.gz > t.sql.gz.sha256
cat t.sql.gz.sha256                               # 해시값  t.sql.gz
sha256sum -c t.sql.gz.sha256                      # t.sql.gz: OK
echo x >> t.sql.gz                                # 파일 끝에 1줄 덧붙여 "변조"
sha256sum -c t.sql.gz.sha256; echo "exit=$?"      # FAILED, exit=1
```

---

## 6. 파일시스템: `mv`의 원자성, 하드 링크

### `mv`는 원자적이다 (같은 파일시스템 안에서)

같은 파일시스템 안의 `mv`는 데이터를 복사하지 않고 **이름표만 바꿉니다.** 그래서 "반쯤 옮겨진 상태"가 없고, 다른 프로그램이 보기엔 "옛 이름" 아니면 "새 이름" 둘 중 하나입니다. 이것을 **원자적(atomic)** 이라고 합니다.

→ [`backup.sh` 357줄](../../db_backup_script/backup.sh#L357): 덤프는 `xxx.sql.gz.partial`에 쓰고, **검증을 통과한 뒤에만** `mv`로 최종 이름을 붙입니다. 그래서 `.sql.gz`로 끝나는 파일은 항상 완성·검증된 파일이라고 믿을 수 있습니다. 중간에 서버가 죽으면 `.partial`만 남고, 다음 실행 때 지웁니다.

→ [`backup.sh` 225줄](../../db_backup_script/backup.sh#L225): `mkdir`도 원자적입니다. 두 프로세스가 동시에 같은 폴더를 만들려 해도 **하나만 성공**합니다. 그래서 중복 실행 방지 잠금으로 씁니다.

### 하드 링크

리눅스에서 파일 이름은 실제 데이터(**inode**)를 가리키는 **이름표**입니다. 하드 링크(`ln 원본 새이름`)는 같은 데이터에 이름표를 하나 더 붙이는 것입니다.

```
daily/shop_20261220.sql.gz  ──┐
                              ├──▶ [inode 15869: 실제 데이터]   링크 수 = 2
weekly/shop_20261220.sql.gz ──┘
```

- 디스크를 **추가로 쓰지 않습니다** (데이터는 하나)
- 이름표 하나를 지워도(`rm daily/...`) 다른 이름표가 남아 있으면 **데이터는 유지**됩니다. 링크 수가 0이 될 때 비로소 지워집니다.
- 제약: 같은 파일시스템 안에서만 가능 → 그래서 실패하면 `cp -p`로 복사하도록 대비해 두었습니다.

→ [`backup.sh` 382줄](../../db_backup_script/backup.sh#L382): 주간·월간 보관본을 `ln -f ... || cp -p ...`로 만듭니다.

### 실습

```bash
# mkdir 잠금
mkdir lockd && echo "첫 번째: 잠금 획득"
mkdir lockd 2>/dev/null || echo "두 번째: 실패 (이미 누가 잡고 있음)"

# 하드 링크
echo data > daily.txt
ln daily.txt weekly.txt
ls -li daily.txt weekly.txt       # 맨 앞 inode 번호가 같고, 링크 수가 2
rm daily.txt
cat weekly.txt                    # data  ← 여전히 남아 있음
ls -li weekly.txt                 # 링크 수 1
```

---

## 7. 프로세스: PID, `kill -0`, `ps`

| 코드 | 뜻 |
|---|---|
| `$$` | 지금 실행 중인 셸(스크립트)의 PID(프로세스 번호) |
| `kill -0 PID` | 신호를 보내지 않고 **그 프로세스가 살아 있는지만** 확인 (종료 코드로) |
| `ps -ef`, `ps -eo args` | 실행 중인 프로세스와 **명령줄 전체**를 보여 줌 |

### 프로젝트에서

- [`backup.sh` 224~242줄 `acquire_lock`](../../db_backup_script/backup.sh#L224): 잠금 폴더에 자기 PID(`$$`)를 적어 둡니다. 다음 실행이 잠금을 발견하면 `kill -0`으로 그 PID가 아직 살아 있는지 봅니다.
  - 살아 있음 → 정말 실행 중 → 종료 코드 3으로 포기
  - 죽어 있음 → 이전 실행이 비정상 종료하면서 남긴 잠금 → 지우고 진행
- **비밀번호를 명령줄에 쓰지 않는 이유:** `ps`는 **다른 사용자의 프로세스 명령줄도** 보여 줍니다. `mysqldump -p비밀번호`처럼 쓰면 같은 서버의 다른 계정이 볼 수 있고, 셸 히스토리(`~/.bash_history`)에도 남습니다. (MySQL 클라이언트는 시작 직후 명령줄의 비밀번호를 가리려고 시도하지만, 그 전에 잠깐 보이는 틈이 있고 MySQL도 경고를 띄웁니다.)
  → 그래서 접속 정보는 권한 600인 `~/.my.cnf`에 두고, Slack Webhook URL도 명령줄 대신 stdin으로 curl에 넘깁니다 ([`backup.sh` 108줄](../../db_backup_script/backup.sh#L108)).

### 실습

```bash
echo $$                                  # 지금 셸의 PID
kill -0 $$ && echo "살아 있음"
kill -0 999999 2>/dev/null || echo "없는 프로세스"

# 명령줄에 넣은 값이 ps에 보이는지 확인
sh -c 'sleep 30' fake -pSecret123 &
ps -eo args | grep Secret123 | grep -v grep    # sh -c sleep 30 fake -pSecret123  ← 그대로 보임
kill %1
```

---

## ✅ 확인 문제

답을 보기 전에 **소리 내어** 설명해 보세요.

<details>
<summary>Q1. <code>backup.sh</code>가 맨 앞에서 <code>umask 077</code>을 하는 이유는?</summary>

백업 파일에는 DB 전체 데이터가 들어 있으므로 다른 계정이 읽으면 안 됩니다. `umask 077`이면 스크립트가 만드는 파일은 처음부터 `600`, 폴더는 `700`이 됩니다. 만든 뒤 `chmod`하는 방식과 달리 "잠깐 열려 있는 틈"이 없습니다.
</details>

<details>
<summary>Q2. crontab에서 <code>>> cron.log 2>&1</code>을 <code>2>&1 >> cron.log</code>로 바꾸면 어떻게 되나요?</summary>

`2>&1`이 먼저 실행되는 시점에 stdout은 아직 원래 위치(cron에서는 메일)를 가리키므로, 에러는 로그 파일에 남지 않습니다. 정상 출력만 로그에 남고 **정작 중요한 에러가 사라집니다.**
</details>

<details>
<summary>Q3. <code>pipefail</code> 없이 <code>mysqldump | gzip > backup.gz</code>를 쓰면 어떤 문제가 생기나요?</summary>

파이프의 종료 코드는 마지막 명령(gzip)의 것이라, mysqldump가 중간에 실패해도 전체는 성공(0)으로 보입니다. 반쯤 쓰인 덤프가 정상 백업처럼 남습니다. `pipefail`을 켜면 파이프 중 하나라도 실패하면 실패로 처리됩니다.
</details>

<details>
<summary>Q4. gzip 검사(<code>gzip -t</code>)와 체크섬(<code>sha256sum -c</code>)은 각각 무엇을 잡고, 둘 다 못 잡는 것은 무엇인가요?</summary>

- `gzip -t`: 압축 형식 손상 (파일이 잘림 등)
- `sha256sum -c`: 체크섬을 만든 뒤에 생긴 변경 (디스크 오류, 변조)
- 둘 다 못 잡는 것: 처음부터 내용이 불완전한 덤프. 압축도 정상이고 체크섬도 그 불완전한 파일 기준으로 만들어지기 때문입니다. 그래서 `-- Dump completed` 표시를 따로 확인합니다.
</details>

<details>
<summary>Q5. 왜 덤프를 바로 최종 파일 이름으로 쓰지 않고 <code>.partial</code>에 쓴 뒤 <code>mv</code> 하나요?</summary>

덤프 도중 서버가 죽으면 반쯤 쓰인 파일이 정상 백업처럼 보일 수 있습니다. 임시 이름에 쓰고 검증을 통과한 뒤에만 `mv`로 최종 이름을 붙이면, 같은 파일시스템 안의 `mv`는 원자적이므로 **최종 이름의 파일은 항상 완성·검증된 파일**이 됩니다.
</details>

<details>
<summary>Q6. 주간 보관본을 복사(<code>cp</code>)가 아니라 하드 링크로 만든 이유는? 일간본이 삭제되면 주간본은 어떻게 되나요?</summary>

하드 링크는 같은 데이터에 이름을 하나 더 붙이는 것이라 디스크를 추가로 쓰지 않습니다. 일간본 이름을 지워도 주간본 이름이 남아 있으면 데이터는 유지됩니다(링크 수가 0이 될 때만 삭제). 단, 같은 파일시스템에서만 되므로 실패하면 `cp -p`로 복사합니다.
</details>

<details>
<summary>Q7. 잠금 폴더가 남아 있을 때, 정말 다른 백업이 실행 중인지 어떻게 구분하나요?</summary>

잠금 폴더 안에 잠금을 잡은 프로세스의 PID를 적어 둡니다. `kill -0 PID`로 그 프로세스가 살아 있는지 확인해서, 살아 있으면 실행 중(종료 코드 3), 죽어 있으면 비정상 종료로 남은 잠금이므로 지우고 진행합니다.
</details>

<details>
<summary>Q8. <code>mysqldump -u backup -pMyPass ...</code>처럼 쓰면 안 되는 이유는?</summary>

`ps`로 같은 서버의 다른 사용자도 명령줄을 볼 수 있고, 셸 히스토리에도 비밀번호가 남습니다. 그래서 권한 600인 접속 정보 파일(`~/.my.cnf`)에 두고 `--defaults-file`로 읽게 합니다.
</details>

---

## 📝 내 정리

> 공부하면서 새로 알게 된 것, 헷갈렸던 것을 직접 적어 보세요.

-
