"""kisa_audit.sh 결과(result.tsv)로 리포트를 만든다.

  python3 report.py <result.tsv> <exceptions.conf> <결과 루트 디렉토리>

만드는 것 (result.tsv 와 같은 폴더):
  result.final.tsv  예외(위험 수용)를 반영한 최종 판정
  report.txt        요약 + 취약 항목 + 이전 점검 대비 변화
  report.html       브라우저용 리포트
그리고 <결과 루트>/latest 링크, node_exporter textfile 지표(security_audit.prom)를 갱신한다.
"""
import csv
import html
import os
import sys
from collections import Counter
from datetime import date, datetime

TSV, EXC, ROOT = sys.argv[1:4]
OUT = os.path.dirname(TSV)
PROM_DIR = "/var/lib/prometheus/node-exporter"
ORDER = ["취약", "수동", "예외", "양호", "해당없음"]
METRIC_NAME = {"양호": "good", "취약": "vulnerable", "수동": "manual", "해당없음": "na", "예외": "exception"}


def read_tsv(path):
    with open(path, encoding="utf-8") as f:
        return list(csv.DictReader(f, delimiter="\t"))


def load_exceptions(path):
    """CODE|사유|승인자|기한(YYYY-MM-DD) 형식. # 은 주석."""
    exc = {}
    if not os.path.exists(path):
        return exc
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        code, reason, approver, until = (line.split("|") + ["", "", ""])[:4]
        exc[code.strip()] = (reason.strip(), approver.strip(), until.strip())
    return exc


rows = read_tsv(TSV)
exceptions = load_exceptions(EXC)
today = date.today()
for r in rows:
    r["original"] = r["result"]
    if r["result"] == "취약" and r["code"] in exceptions:
        reason, approver, until = exceptions[r["code"]]
        expired = until and datetime.strptime(until, "%Y-%m-%d").date() < today
        if expired:
            r["detail"] += f" [예외 기한 만료: {until}]"
        else:
            r["result"] = "예외"
            r["detail"] += f" [예외 사유: {reason} / 승인: {approver} / 기한: {until or '없음'}]"

final = os.path.join(OUT, "result.final.tsv")
with open(final, "w", encoding="utf-8", newline="") as f:
    w = csv.DictWriter(f, fieldnames=list(rows[0].keys()), delimiter="\t")
    w.writeheader()
    w.writerows(rows)

# 이전 점검 결과 (같은 루트의 직전 폴더)
runs = sorted(d for d in os.listdir(ROOT) if d[:8].isdigit() and os.path.isdir(os.path.join(ROOT, d)))
cur = os.path.basename(OUT)
prev_runs = [d for d in runs if d < cur and os.path.exists(os.path.join(ROOT, d, "result.final.tsv"))]
changes = []
prev_name = None
if prev_runs:
    prev_name = prev_runs[-1]
    prev = {r["code"]: r for r in read_tsv(os.path.join(ROOT, prev_name, "result.final.tsv"))}
    for r in rows:
        p = prev.get(r["code"])
        if p and p["result"] != r["result"]:
            changes.append((r["code"], r["title"], p["result"], r["result"]))

count = Counter(r["result"] for r in rows)
checked = len(rows) - count["해당없음"]
score = round(100 * (count["양호"] + count["예외"]) / max(1, checked - count["수동"]), 1)
host = os.uname().nodename
when = datetime.strptime(cur, "%Y%m%d_%H%M%S").strftime("%Y-%m-%d %H:%M:%S")

# ── 텍스트 리포트 ──
lines = [
    f"보안 취약점 점검 결과 - {host} ({when})",
    f"전체 {len(rows)}개: " + ", ".join(f"{k} {count[k]}" for k in ORDER),
    f"양호율 (양호+예외 / 자동 판정 항목): {score}%",
    "",
    "[취약 항목]",
]
lines += [f"  {r['code']:6} {r['title']}\n         현재: {r['detail']}\n         조치: {r['action']}"
          for r in rows if r["result"] == "취약"] or ["  없음"]
lines += ["", "[예외(위험 수용) 항목]"]
lines += [f"  {r['code']:6} {r['title']} - {r['detail']}" for r in rows if r["result"] == "예외"] or ["  없음"]
lines += ["", f"[이전 점검 대비 변화] (이전: {prev_name or '없음'})"]
lines += [f"  {c:6} {t}: {a} → {b}" for c, t, a, b in changes] or ["  변화 없음" if prev_name else "  첫 점검"]
open(os.path.join(OUT, "report.txt"), "w", encoding="utf-8").write("\n".join(lines) + "\n")

# ── HTML 리포트 ──
color = {"양호": "#2e7d32", "취약": "#c62828", "수동": "#ef6c00", "예외": "#6a1b9a", "해당없음": "#757575"}
e = html.escape
cards = "".join(
    f'<div class="card" style="border-color:{color[k]}"><b style="color:{color[k]}">{count[k]}</b><span>{k}</span></div>'
    for k in ORDER)
change_html = "".join(f"<li><b>{e(c)}</b> {e(t)}: {e(a)} → <b>{e(b)}</b></li>" for c, t, a, b in changes) \
    or f"<li>{'변화 없음' if prev_name else '첫 점검'}</li>"
trs = "".join(
    f'<tr><td>{e(r["code"])}</td><td>{e(r["category"])}</td><td>{e(r["title"])}</td>'
    f'<td><span class="badge" style="background:{color[r["result"]]}">{e(r["result"])}</span></td>'
    f'<td>{e(r["detail"])}</td><td>{e(r["action"])}</td></tr>'
    for r in sorted(rows, key=lambda r: (ORDER.index(r["result"]), r["code"])))
page = f"""<!DOCTYPE html><html lang="ko"><head><meta charset="utf-8">
<title>보안 취약점 점검 - {e(host)} {e(when)}</title>
<style>
body{{font-family:system-ui,'Malgun Gothic',sans-serif;margin:2rem;color:#222;max-width:1400px}}
.cards{{display:flex;gap:.8rem;margin:1rem 0}}
.card{{border:2px solid;border-radius:8px;padding:.6rem 1.2rem;text-align:center;min-width:5rem}}
.card b{{display:block;font-size:1.8rem}}
table{{border-collapse:collapse;width:100%;font-size:.88rem}}
th,td{{border:1px solid #ddd;padding:.4rem .5rem;vertical-align:top;text-align:left}}
th{{background:#f5f5f5}}
.badge{{color:#fff;border-radius:4px;padding:.1rem .45rem;white-space:nowrap}}
.meta{{color:#666}}
</style></head><body>
<h1>Linux 서버 보안 취약점 점검 결과</h1>
<p class="meta">대상: <b>{e(host)}</b> · 점검 시각: {e(when)} · 기준: KISA 주요정보통신기반시설 Unix 서버 항목(2021년판 번호) + 추가 항목(EX)</p>
<div class="cards">{cards}</div>
<p>양호율(양호+예외 / 자동 판정 항목): <b>{score}%</b></p>
<h2>이전 점검 대비 변화</h2><p class="meta">이전 점검: {e(prev_name or '없음')}</p><ul>{change_html}</ul>
<h2>항목별 결과</h2>
<table><tr><th>코드</th><th>분류</th><th>항목</th><th>판정</th><th>현재 상태</th><th>조치 방법</th></tr>{trs}</table>
</body></html>"""
open(os.path.join(OUT, "report.html"), "w", encoding="utf-8").write(page)

# ── latest 링크 ──
latest = os.path.join(ROOT, "latest")
if os.path.islink(latest):
    os.remove(latest)
if not os.path.exists(latest):
    os.symlink(cur, latest)

# ── Prometheus 지표 (모니터링 연동) ──
if os.path.isdir(PROM_DIR):
    tmp = os.path.join(PROM_DIR, ".security_audit.prom.tmp")
    with open(tmp, "w") as f:
        f.write("# HELP security_audit_items 보안 점검 항목 수 (판정별)\n# TYPE security_audit_items gauge\n")
        for k, v in METRIC_NAME.items():
            f.write(f'security_audit_items{{result="{v}"}} {count[k]}\n')
        f.write("# HELP security_audit_last_run_timestamp_seconds 마지막 보안 점검 시각\n"
                "# TYPE security_audit_last_run_timestamp_seconds gauge\n"
                f"security_audit_last_run_timestamp_seconds {int(datetime.strptime(cur, '%Y%m%d_%H%M%S').timestamp())}\n")
        f.write("# HELP security_audit_vulnerable 취약 항목 (1=취약)\n# TYPE security_audit_vulnerable gauge\n")
        for r in rows:
            if r["result"] == "취약":
                f.write(f'security_audit_vulnerable{{code="{r["code"]}"}} 1\n')
    os.chmod(tmp, 0o644)
    os.replace(tmp, os.path.join(PROM_DIR, "security_audit.prom"))

print("\n".join(lines[:3]))
print(f"리포트: {OUT}/report.html")
