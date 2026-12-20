# shellcheck shell=sh
# 로그인 셸 보안 설정 (KISA U-54 세션 타임아웃, U-56 UMASK)
# 10분 동안 입력이 없으면 셸 종료. readonly 라 사용자가 해제할 수 없다.
if [ "${TMOUT:-}" != "600" ]; then
  TMOUT=600
  readonly TMOUT
  export TMOUT
fi
# Ubuntu 기본(pam_umask + 사용자 전용 그룹)은 002 → 그룹 쓰기 허용. 022 로 고정
umask 022
