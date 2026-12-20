#!/usr/bin/env bash
#
# kisa_audit.sh - Linux 서버 보안 취약점 자동 점검
#
# 기준: KISA 「주요정보통신기반시설 기술적 취약점 분석·평가 방법 상세가이드」 Unix 서버 항목 (2021년판 번호)
#       + 일부 추가 항목(EX-, CIS Benchmark 참고). Ubuntu 기준으로 점검 방법을 맞췄습니다.
#       ※ 가이드는 개정될 수 있으므로 실제 적용 시 최신판의 항목 번호·기준을 확인하세요.
#
# 사용법:  sudo ./kisa_audit.sh [-o 결과디렉토리] [-e 예외파일]
#   결과: <결과디렉토리>/<시각>/result.tsv, report.html, report.txt (+ 이전 결과와 비교)
#   기본 결과 디렉토리: /var/log/security_audit
#
# 판정: 양호 / 취약 / 수동(사람이 확인) / 해당없음 / 예외(위험 수용, exceptions.conf)
# 종료 코드: 0 취약 없음 / 1 취약 항목 있음 / 2 실행 오류
#
# 이 스크립트는 읽기만 하고 시스템을 바꾸지 않습니다.

set -uo pipefail
export LC_ALL=C.UTF-8

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_ROOT="/var/log/security_audit"
EXCEPTIONS="$SCRIPT_DIR/exceptions.conf"

while getopts ":o:e:h" opt; do
  case "$opt" in
    o) OUT_ROOT="$OPTARG" ;;
    e) EXCEPTIONS="$OPTARG" ;;
    h) sed -n '3,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "알 수 없는 옵션" >&2; exit 2 ;;
  esac
done

[[ $EUID -eq 0 ]] || { echo "root 권한이 필요합니다: sudo $0" >&2; exit 2; }

TS="$(date '+%Y%m%d_%H%M%S')"
OUT="$OUT_ROOT/$TS"
mkdir -p "$OUT" && chmod 700 "$OUT_ROOT"
TSV="$OUT/result.tsv"
printf 'code\tcategory\ttitle\tresult\tdetail\taction\n' > "$TSV"

# ---------------------------------------------------------------------------
# 공통 함수
# ---------------------------------------------------------------------------
# 결과 기록: r 코드 분류 "제목" 판정 "현재 상태" "조치 방법"
r() {
  local detail="${5//$'\t'/ }" action="${6//$'\t'/ }"
  detail="${detail//$'\n'/; }"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$detail" "$action" >> "$TSV"
  printf '  %-6s %-8s %s\n' "$1" "$4" "$3"
}

# 파일 권한 점검: perm_check 파일 소유자 최대권한(8진수)  → "ok" 또는 현재 상태 문자열
perm_ok() {
  local f="$1" owner="$2" max="$3" cur_owner cur_mode
  [[ -e "$f" ]] || { echo "missing"; return; }
  cur_owner="$(stat -c '%U' "$f")"; cur_mode="$(stat -c '%a' "$f")"
  # 현재 권한에 최대 권한 밖의 비트가 있으면 초과
  if [[ "$cur_owner" == "$owner" ]] && (( (8#$cur_mode & ~8#$max) == 0 )); then echo "ok"
  else echo "$cur_owner:$cur_mode"; fi
}

sshd_val() { sshd -T 2>/dev/null | awk -v k="$1" '$1 == k { $1=""; sub(/^ /, ""); print; exit }'; }
listening() { ss -ltn 2>/dev/null | awk 'NR>1 {print $4}' | grep -qE "[:.]$1\$"; }
login_defs() { awk -v k="$1" '$1 == k {print $2}' /etc/login.defs | tail -n 1; }
pwq() {  # pwquality 설정값 (conf.d 포함, 마지막 값 우선)
  cat /etc/security/pwquality.conf /etc/security/pwquality.conf.d/*.conf 2>/dev/null \
    | sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\(-\{0,1\}[0-9]*\).*/\1/p" | tail -n 1
}
human_users() { awk -F: '$3 >= 1000 && $3 < 65534 {print $1":"$6}' /etc/passwd; }

echo "보안 취약점 점검 시작: $(hostname) $(date '+%F %T')"
echo

# ---------------------------------------------------------------------------
# 1. 계정 관리
# ---------------------------------------------------------------------------
C="계정 관리"

v="$(sshd_val permitrootlogin)"
if ! command -v sshd >/dev/null; then r U-01 "$C" "root 계정 원격 접속 제한" 해당없음 "SSH 서버 미설치" ""
elif [[ "$v" == "no" ]]; then r U-01 "$C" "root 계정 원격 접속 제한" 양호 "PermitRootLogin no" ""
else r U-01 "$C" "root 계정 원격 접속 제한" 취약 "PermitRootLogin $v" "sshd 설정에 PermitRootLogin no"; fi

minlen="$(pwq minlen)"; minclass="$(pwq minclass)"
dc="$(pwq dcredit)"; uc="$(pwq ucredit)"; lc="$(pwq lcredit)"; oc="$(pwq ocredit)"
classes=0; for c in "$dc" "$uc" "$lc" "$oc"; do [[ "$c" =~ ^-[1-9] ]] && classes=$((classes + 1)); done
(( ${minclass:-0} > classes )) && classes=${minclass:-0}
if ! grep -q pam_pwquality /etc/pam.d/common-password 2>/dev/null; then
  r U-02 "$C" "패스워드 복잡성 설정" 취약 "pam_pwquality 미적용" "libpam-pwquality 설치, 복잡성 규칙 설정"
elif (( ${minlen:-0} >= 8 && classes >= 3 )); then
  r U-02 "$C" "패스워드 복잡성 설정" 양호 "minlen=${minlen} 문자 종류 ${classes}종 이상" ""
else
  r U-02 "$C" "패스워드 복잡성 설정" 취약 "minlen=${minlen:-기본값} 요구 문자 종류 ${classes}종" "minlen=8 이상, 영문 대·소문자·숫자·특수문자 중 3종 이상(minclass=3)"
fi

deny="$(sed -n 's/^[[:space:]]*deny[[:space:]]*=[[:space:]]*\([0-9]*\).*/\1/p' /etc/security/faillock.conf 2>/dev/null | tail -n 1)"
if grep -q pam_faillock /etc/pam.d/common-auth 2>/dev/null && [[ -n "$deny" ]] && (( deny > 0 && deny <= 10 )); then
  r U-03 "$C" "계정 잠금 임계값 설정" 양호 "pam_faillock deny=$deny" ""
else
  r U-03 "$C" "계정 잠금 임계값 설정" 취약 "pam_faillock $(grep -q pam_faillock /etc/pam.d/common-auth 2>/dev/null && echo 적용 || echo 미적용), deny=${deny:-미설정}" "pam_faillock 적용, 10회 이하 실패 시 잠금"
fi

bad="$(awk -F: '$2 != "x" {print $1}' /etc/passwd | paste -sd, -)"
if [[ -z "$bad" ]]; then r U-04 "$C" "패스워드 파일 보호" 양호 "모든 계정이 shadow 사용" ""
else r U-04 "$C" "패스워드 파일 보호" 취약 "passwd에 패스워드 필드가 있는 계정: $bad" "pwconv 로 shadow 사용"; fi

uid0="$(awk -F: '$3 == 0 && $1 != "root" {print $1}' /etc/passwd | paste -sd, -)"
if [[ -z "$uid0" ]]; then r U-44 "$C" "root 이외의 UID 0 금지" 양호 "UID 0 은 root 만" ""
else r U-44 "$C" "root 이외의 UID 0 금지" 취약 "UID 0 계정: $uid0" "해당 계정의 UID 변경 또는 삭제"; fi

if grep -qE '^[[:space:]]*auth[[:space:]]+required[[:space:]]+pam_wheel\.so' /etc/pam.d/su; then
  r U-45 "$C" "root 계정 su 제한" 양호 "pam_wheel 적용: $(grep -E '^[[:space:]]*auth[[:space:]]+required[[:space:]]+pam_wheel' /etc/pam.d/su | xargs)" ""
else
  r U-45 "$C" "root 계정 su 제한" 취약 "pam_wheel 미적용 (모든 사용자가 su 시도 가능)" "/etc/pam.d/su 에 auth required pam_wheel.so use_uid group=sudo"
fi

if (( ${minlen:-0} >= 8 )); then r U-46 "$C" "패스워드 최소 길이 설정" 양호 "minlen=$minlen" ""
else r U-46 "$C" "패스워드 최소 길이 설정" 취약 "minlen=${minlen:-미설정(기본 8 미만 허용 가능)}" "pwquality minlen=8 이상"; fi

maxd="$(login_defs PASS_MAX_DAYS)"
if [[ -n "$maxd" ]] && (( maxd <= 90 )); then r U-47 "$C" "패스워드 최대 사용기간 설정" 양호 "PASS_MAX_DAYS=$maxd" ""
else r U-47 "$C" "패스워드 최대 사용기간 설정" 취약 "PASS_MAX_DAYS=${maxd:-미설정}" "/etc/login.defs PASS_MAX_DAYS 90 이하, 기존 계정은 chage -M 90"; fi

mind="$(login_defs PASS_MIN_DAYS)"
if [[ -n "$mind" ]] && (( mind >= 1 )); then r U-48 "$C" "패스워드 최소 사용기간 설정" 양호 "PASS_MIN_DAYS=$mind" ""
else r U-48 "$C" "패스워드 최소 사용기간 설정" 취약 "PASS_MIN_DAYS=${mind:-미설정}" "/etc/login.defs PASS_MIN_DAYS 1 이상"; fi

# 기본 시스템 계정 중 로그인 가능한 셸을 가진 계정 (root, sync/shutdown/halt 제외)
shells="$(awk -F: '$3 < 1000 && $1 != "root" && $1 !~ /^(sync|shutdown|halt)$/ && $7 !~ /(nologin|false)$/ {print $1"("$7")"}' /etc/passwd | paste -sd, -)"
if [[ -z "$shells" ]]; then r U-53 "$C" "사용자 shell 점검" 양호 "시스템 계정은 모두 nologin/false" ""
else r U-53 "$C" "사용자 shell 점검" 취약 "로그인 셸을 가진 시스템 계정: $shells" "usermod -s /usr/sbin/nologin <계정>"; fi

r U-49 "$C" "불필요한 계정 제거" 수동 "일반 계정(UID 1000 이상): $(human_users | cut -d: -f1 | paste -sd, -)" "퇴사자·미사용 계정 여부를 담당자가 확인"

r U-50 "$C" "관리자 그룹에 최소한의 계정 포함" 수동 "sudo 그룹: $(getent group sudo | cut -d: -f4), root 그룹: $(getent group root | cut -d: -f4)" "관리자 권한이 꼭 필요한 계정만 남김"

nogid="$(awk -F: 'NR==FNR {g[$3]=1; next} !($4 in g) {print $1"("$4")"}' /etc/group /etc/passwd | paste -sd, -)"
if [[ -z "$nogid" ]]; then r U-51 "$C" "계정이 존재하지 않는 GID 금지" 양호 "모든 계정의 기본 그룹이 존재" ""
else r U-51 "$C" "계정이 존재하지 않는 GID 금지" 취약 "$nogid" "그룹 생성 또는 계정 GID 수정"; fi

dupuid="$(awk -F: '{c[$3]++; n[$3]=n[$3]" "$1} END {for (u in c) if (c[u] > 1) print u":"n[u]}' /etc/passwd | paste -sd, -)"
if [[ -z "$dupuid" ]]; then r U-52 "$C" "동일한 UID 금지" 양호 "중복 UID 없음" ""
else r U-52 "$C" "동일한 UID 금지" 취약 "$dupuid" "중복 UID 정리"; fi

tmout="$(grep -hsE '^[[:space:]]*(readonly[[:space:]]+|export[[:space:]]+)?TMOUT=' /etc/profile /etc/profile.d/*.sh /etc/bash.bashrc | sed 's/.*TMOUT=\([0-9]*\).*/\1/' | tail -n 1)"
if [[ -n "$tmout" ]] && (( tmout > 0 && tmout <= 600 )); then r U-54 "$C" "Session Timeout 설정" 양호 "TMOUT=$tmout" ""
else r U-54 "$C" "Session Timeout 설정" 취약 "TMOUT=${tmout:-미설정}" "/etc/profile.d 에 TMOUT=600 (readonly)"; fi

# ---------------------------------------------------------------------------
# 2. 파일 및 디렉토리 관리
# ---------------------------------------------------------------------------
C="파일 및 디렉토리 관리"

rootpath="$(su - root -c 'echo $PATH' 2>/dev/null)"
if [[ ":$rootpath:" =~ :\.?: ]] || [[ "$rootpath" =~ (^|:)\.(:|$) ]]; then
  r U-05 "$C" "root 홈, 패스 디렉터리 권한 및 패스 설정" 취약 "PATH에 '.' 또는 빈 항목: $rootpath" "PATH 에서 '.' 과 '::' 제거"
else
  r U-05 "$C" "root 홈, 패스 디렉터리 권한 및 패스 설정" 양호 "root PATH 에 현재 디렉터리 없음" ""
fi

orphans="$(find / -xdev \( -path /proc -o -path /sys -o -path /run \) -prune -o \( -nouser -o -nogroup \) -print 2>/dev/null | head -n 20)"
if [[ -z "$orphans" ]]; then r U-06 "$C" "파일 및 디렉터리 소유자 설정" 양호 "소유자·그룹이 없는 파일 없음" ""
else r U-06 "$C" "파일 및 디렉터리 소유자 설정" 취약 "$(wc -l <<< "$orphans")개 (일부): $(head -n 5 <<< "$orphans" | paste -sd, -)" "소유자 지정 또는 불필요 시 삭제"; fi

check_perm() {  # check_perm 코드 "제목" 파일 소유자 최대권한
  local res; res="$(perm_ok "$3" "$4" "$5")"
  if [[ "$res" == "ok" ]]; then r "$1" "$C" "$2" 양호 "$3 $(stat -c '%U:%G %a' "$3")" ""
  elif [[ "$res" == "missing" ]]; then r "$1" "$C" "$2" 해당없음 "$3 없음" ""
  else r "$1" "$C" "$2" 취약 "$3 $(stat -c '%U:%G %a' "$3") (기준: 소유자 $4, $5 이하)" "chown $4 $3; chmod $5 $3"; fi
}
check_perm U-07 "/etc/passwd 파일 소유자 및 권한 설정" /etc/passwd root 644
check_perm U-08 "/etc/shadow 파일 소유자 및 권한 설정" /etc/shadow root 400
check_perm U-09 "/etc/hosts 파일 소유자 및 권한 설정" /etc/hosts root 600
if [[ -e /etc/inetd.conf || -e /etc/xinetd.conf ]]; then
  check_perm U-10 "/etc/(x)inetd.conf 파일 소유자 및 권한 설정" "$( [[ -e /etc/xinetd.conf ]] && echo /etc/xinetd.conf || echo /etc/inetd.conf)" root 600
else r U-10 "$C" "/etc/(x)inetd.conf 파일 소유자 및 권한 설정" 해당없음 "inetd/xinetd 미사용" ""; fi
check_perm U-11 "/etc/(r)syslog.conf 파일 소유자 및 권한 설정" /etc/rsyslog.conf root 640
check_perm U-12 "/etc/services 파일 소유자 및 권한 설정" /etc/services root 644

suid="$(find / -xdev \( -path /proc -o -path /sys \) -prune -o -type f \( -perm -4000 -o -perm -2000 \) -print 2>/dev/null | sort)"
r U-13 "$C" "SUID, SGID, sticky bit 설정 파일 점검" 수동 "$(wc -l <<< "$suid")개: $(xargs -n1 basename <<< "$suid" | paste -sd, -)" "불필요한 SUID/SGID 제거 (chmod -s), 목록을 기준선으로 관리"

badenv=""
while IFS=: read -r u home; do
  for f in .profile .bashrc .bash_profile .bash_login .bash_logout; do
    [[ -e "$home/$f" ]] || continue
    o="$(stat -c '%U' "$home/$f")"; m="$(stat -c '%a' "$home/$f")"
    if [[ "$o" != "$u" && "$o" != root ]] || (( (8#$m & 8#022) != 0 )); then badenv+="$home/$f($o:$m) "; fi
  done
done < <(human_users; echo "root:/root")
if [[ -z "$badenv" ]]; then r U-14 "$C" "사용자, 시스템 시작파일 및 환경파일 소유자 및 권한 설정" 양호 "환경 파일 소유자·권한 정상" ""
else r U-14 "$C" "사용자, 시스템 시작파일 및 환경파일 소유자 및 권한 설정" 취약 "$badenv" "소유자를 해당 사용자로, 그룹·기타 쓰기 권한 제거"; fi

ww="$(find / -xdev \( -path /proc -o -path /sys -o -path /tmp -o -path /var/tmp -o -path /dev/shm \) -prune -o -type f -perm -0002 -print 2>/dev/null | head -n 20)"
if [[ -z "$ww" ]]; then r U-15 "$C" "world writable 파일 점검" 양호 "모든 사용자가 쓸 수 있는 파일 없음" ""
else r U-15 "$C" "world writable 파일 점검" 취약 "$(wc -l <<< "$ww")개: $(head -n 5 <<< "$ww" | paste -sd, -)" "chmod o-w"; fi

devf="$(find /dev -type f 2>/dev/null | head -n 10)"
if [[ -z "$devf" ]]; then r U-16 "$C" "/dev에 존재하지 않는 device 파일 점검" 양호 "/dev 에 일반 파일 없음" ""
else r U-16 "$C" "/dev에 존재하지 않는 device 파일 점검" 취약 "$devf" "확인 후 삭제"; fi

rh="$(ls /etc/hosts.equiv 2>/dev/null; while IFS=: read -r u home; do ls "$home/.rhosts" 2>/dev/null; done < <(human_users; echo "root:/root"))"
if [[ -z "$rh" ]]; then r U-17 "$C" "\$HOME/.rhosts, hosts.equiv 사용 금지" 양호 "파일 없음" ""
else r U-17 "$C" "\$HOME/.rhosts, hosts.equiv 사용 금지" 취약 "$rh" "파일 삭제"; fi

if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
  r U-18 "$C" "접속 IP 및 포트 제한" 양호 "ufw 활성, 기본 정책: $(ufw status verbose | sed -n 's/^Default: //p')" ""
else
  r U-18 "$C" "접속 IP 및 포트 제한" 취약 "호스트 방화벽 비활성" "ufw default deny incoming, 필요한 포트만 허용"
fi

# 설정 파일 문구가 아니라 실제 로그인 셸에 적용되는 값으로 판정한다
# (Ubuntu 26.04 는 login.defs 에 UMASK 줄이 없어도 pam_umask 기본값 022 가 적용됨)
um_cfg="$(login_defs UMASK)"
first_user="$(human_users | head -n 1 | cut -d: -f1)"
um_eff="$(su -l "${first_user:-root}" -s /bin/bash -c umask 2>/dev/null | tail -n 1)"
if [[ "$um_eff" =~ ^[0-7]+$ ]] && (( (8#$um_eff & 8#022) == 8#022 )); then
  r U-56 "$C" "UMASK 설정 관리" 양호 "실제 적용 umask=$um_eff (${first_user:-root} 로그인 셸), login.defs UMASK=${um_cfg:-명시 안 됨}" ""
else
  r U-56 "$C" "UMASK 설정 관리" 취약 "실제 적용 umask=${um_eff:-확인 불가}, login.defs UMASK=${um_cfg:-명시 안 됨}" "/etc/login.defs UMASK 022 이상"
fi

badhome=""; nohome=""
while IFS=: read -r u home; do
  if [[ ! -d "$home" ]]; then nohome+="$u($home) "; continue; fi
  o="$(stat -c '%U' "$home")"; m="$(stat -c '%a' "$home")"
  if [[ "$o" != "$u" ]] || (( (8#$m & 8#002) != 0 )); then badhome+="$home($o:$m) "; fi
done < <(human_users)
if [[ -z "$badhome" ]]; then r U-57 "$C" "홈디렉토리 소유자 및 권한 설정" 양호 "홈 디렉터리 소유자·권한 정상" ""
else r U-57 "$C" "홈디렉토리 소유자 및 권한 설정" 취약 "$badhome" "chown 사용자, chmod o-w"; fi
if [[ -z "$nohome" ]]; then r U-58 "$C" "홈디렉토리로 지정한 디렉토리의 존재 관리" 양호 "모든 일반 계정의 홈 디렉터리 존재" ""
else r U-58 "$C" "홈디렉토리로 지정한 디렉토리의 존재 관리" 취약 "$nohome" "홈 디렉터리 생성 또는 계정 정리"; fi

# ---------------------------------------------------------------------------
# 3. 서비스 관리
# ---------------------------------------------------------------------------
C="서비스 관리"
port_service() {  # port_service 코드 "제목" "서비스 이름" 포트...
  local code="$1" title="$2" name="$3"; shift 3
  local p open=""
  for p in "$@"; do listening "$p" && open+="$p "; done
  if [[ -z "$open" ]]; then r "$code" "$C" "$title" 양호 "$name 미사용 (포트 $* 대기 없음)" ""
  else r "$code" "$C" "$title" 취약 "$name 사용 중 (포트 $open)" "서비스 중지 및 비활성화"; fi
}
port_service U-19 "Finger 서비스 비활성화" finger 79
port_service U-21 "r 계열 서비스 비활성화" "rsh/rlogin/rexec" 512 513 514
port_service U-24 "NFS 서비스 비활성화" NFS 2049
port_service U-61 "FTP 서비스 확인" FTP 21

check_perm_cron() {
  local res; res="$(perm_ok /etc/crontab root 640)"
  if [[ "$res" == "ok" ]]; then r U-22 "$C" "cron 파일 소유자 및 권한설정" 양호 "/etc/crontab $(stat -c '%U %a' /etc/crontab)" ""
  else r U-22 "$C" "cron 파일 소유자 및 권한설정" 취약 "/etc/crontab $(stat -c '%U:%G %a' /etc/crontab) (기준: root, 640 이하)" "chmod 640 /etc/crontab"; fi
}
check_perm_cron

if listening 23; then r U-60 "$C" "ssh 원격접속 허용" 취약 "telnet(23) 사용 중" "telnet 중지, SSH 사용"
elif command -v sshd >/dev/null; then r U-60 "$C" "ssh 원격접속 허용" 양호 "telnet 미사용, SSH 사용" ""
else r U-60 "$C" "ssh 원격접속 허용" 수동 "SSH 서버 미설치" "원격 관리가 필요하면 SSH 사용"; fi

banner="$(sshd_val banner)"
if [[ -s /etc/issue.net && -n "$banner" && "$banner" != "none" ]] && ! grep -qiE 'ubuntu|debian|\\[rvsm]' /etc/issue.net; then
  r U-68 "$C" "로그온 시 경고 메시지 제공" 양호 "SSH Banner $banner" ""
else
  r U-68 "$C" "로그온 시 경고 메시지 제공" 취약 "SSH Banner=${banner:-none}, issue.net: $(head -c 60 /etc/issue.net 2>/dev/null | tr '\n' ' ')" "경고 문구 작성(OS 정보 노출 금지), sshd Banner 설정"
fi

# 추가 항목 (CIS Benchmark 참고)
pa="$(sshd_val passwordauthentication)"
if [[ "$pa" == "no" ]]; then r EX-01 "$C" "SSH 비밀번호 인증 차단 (키 인증만)" 양호 "PasswordAuthentication no" ""
else r EX-01 "$C" "SSH 비밀번호 인증 차단 (키 인증만)" 취약 "PasswordAuthentication ${pa:-?}" "PasswordAuthentication no, 공개키 인증 사용"; fi

mat="$(sshd_val maxauthtries)"
if [[ -n "$mat" ]] && (( mat <= 4 )); then r EX-02 "$C" "SSH 인증 시도 횟수 제한" 양호 "MaxAuthTries $mat" ""
else r EX-02 "$C" "SSH 인증 시도 횟수 제한" 취약 "MaxAuthTries ${mat:-?}" "MaxAuthTries 3"; fi

x11="$(sshd_val x11forwarding)"
if [[ "$x11" == "no" ]]; then r EX-03 "$C" "SSH X11 포워딩 차단" 양호 "X11Forwarding no" ""
else r EX-03 "$C" "SSH X11 포워딩 차단" 취약 "X11Forwarding ${x11:-?}" "X11Forwarding no"; fi

if systemctl is-active --quiet fail2ban && fail2ban-client status sshd >/dev/null 2>&1; then
  r EX-04 "$C" "SSH 무차별 대입 차단 (fail2ban)" 양호 "sshd jail 동작, 차단 중 $(fail2ban-client status sshd | sed -n 's/.*Currently banned:[[:space:]]*//p')개" ""
else r EX-04 "$C" "SSH 무차별 대입 차단 (fail2ban)" 취약 "fail2ban sshd jail 미동작" "fail2ban sshd jail 활성화"; fi

# ---------------------------------------------------------------------------
# 4. 패치 관리
# ---------------------------------------------------------------------------
C="패치 관리"
sec="$(apt-get -s -o Debug::NoLocking=1 upgrade 2>/dev/null | grep -c '^Inst .*-security')"
all="$(apt-get -s -o Debug::NoLocking=1 upgrade 2>/dev/null | grep -c '^Inst ')"
lists_age=$(( ( $(date +%s) - $(stat -c %Y /var/lib/apt/lists 2>/dev/null || echo 0) ) / 86400 ))
if (( sec == 0 )); then r U-42 "$C" "최신 보안패치 및 벤더 권고사항 적용" 양호 "미적용 보안 업데이트 0건 (전체 업데이트 ${all}건, 패키지 목록 ${lists_age}일 전 갱신)" ""
else r U-42 "$C" "최신 보안패치 및 벤더 권고사항 적용" 취약 "미적용 보안 업데이트 ${sec}건 (전체 ${all}건)" "apt-get update && apt-get upgrade (변경 관리 절차에 따라)"; fi
if systemctl is-enabled --quiet unattended-upgrades 2>/dev/null; then
  r EX-05 "$C" "보안 업데이트 자동 적용" 양호 "unattended-upgrades 활성" ""
else r EX-05 "$C" "보안 업데이트 자동 적용" 수동 "unattended-upgrades 비활성" "운영 정책에 따라 자동 보안 업데이트 검토"; fi

# ---------------------------------------------------------------------------
# 5. 로그 관리
# ---------------------------------------------------------------------------
C="로그 관리"
if systemctl is-active --quiet rsyslog && grep -hsE '^[^#]*auth(,authpriv)?\.\*' /etc/rsyslog.conf /etc/rsyslog.d/*.conf | grep -q auth.log; then
  r U-72 "$C" "정책에 따른 시스템 로깅 설정" 양호 "rsyslog 동작, 인증 로그 /var/log/auth.log 기록" ""
else r U-72 "$C" "정책에 따른 시스템 로깅 설정" 취약 "rsyslog 또는 인증 로그 설정 없음" "rsyslog 에 auth,authpriv.* /var/log/auth.log"; fi

r U-43 "$C" "로그의 정기적 검토 및 보고" 수동 "정기 검토 절차는 사람이 확인 (보안 지표는 모니터링 연동)" "인증 실패·sudo 사용·차단 이력을 주기적으로 검토하고 기록"

# 기존 sudo 는 sudoers 의 logfile, sudo-rs(Ubuntu 25.10+)는 rsyslog 규칙으로 분리
sudo_rsyslog="$(grep -lsE "programname[[:space:]]*==[[:space:]]*'sudo'.*sudo\.log" /etc/rsyslog.d/*.conf | head -n 1)"
if grep -qsE '^[[:space:]]*Defaults[[:space:]]+logfile' /etc/sudoers /etc/sudoers.d/*; then
  r EX-06 "$C" "관리자 명령(sudo) 사용 기록" 양호 "sudoers logfile 설정" ""
elif [[ -n "$sudo_rsyslog" ]] && systemctl is-active --quiet rsyslog; then
  r EX-06 "$C" "관리자 명령(sudo) 사용 기록" 양호 "rsyslog 로 /var/log/sudo.log 분리 ($sudo_rsyslog, $(sudo --version 2>/dev/null | head -n 1))" ""
else r EX-06 "$C" "관리자 명령(sudo) 사용 기록" 취약 "sudo 전용 로그 없음 (auth.log 에만 기록)" "rsyslog: if \$programname == 'sudo' then /var/log/sudo.log (sudo-rs) 또는 sudoers logfile"; fi

if [[ -s /var/lib/aide/aide.db ]]; then
  r EX-07 "$C" "중요 파일 무결성 점검 (AIDE)" 양호 "기준 DB 있음 ($(date -r /var/lib/aide/aide.db '+%F %T'))" ""
else r EX-07 "$C" "중요 파일 무결성 점검 (AIDE)" 취약 "AIDE 기준 DB 없음" "AIDE 설정 후 기준 DB 생성, 정기 점검"; fi

# ---------------------------------------------------------------------------
# 예외 적용 + 리포트
# ---------------------------------------------------------------------------
echo
python3 "$SCRIPT_DIR/report.py" "$TSV" "$EXCEPTIONS" "$OUT_ROOT"
vuln="$(awk -F'\t' 'NR > 1 && $4 == "취약"' "$OUT/result.final.tsv" | wc -l)"
(( vuln == 0 ))
