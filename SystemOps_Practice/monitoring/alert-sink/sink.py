"""알림 수신 확인용 웹훅 서버 (Slack 대신 사용하는 실습용).

Alertmanager 가 보낸 알림을 data/alerts.jsonl 에 한 줄씩 기록하고, 사람이 읽기 쉬운 요약을 표준 출력에 남긴다.
  docker logs mon-alert-sink     # 요약 보기
  tail data/alerts.jsonl         # 원본 보기
"""
import json
import os
from datetime import datetime
from http.server import BaseHTTPRequestHandler, HTTPServer

LOG = os.path.join(os.path.dirname(os.path.abspath(__file__)), "data", "alerts.jsonl")
os.makedirs(os.path.dirname(LOG), exist_ok=True)


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        received = datetime.now().astimezone().isoformat(timespec="seconds")
        try:
            payload = json.loads(body)
        except json.JSONDecodeError:
            self.send_response(400)
            self.end_headers()
            return

        with open(LOG, "a", encoding="utf-8") as f:
            for alert in payload.get("alerts", []):
                record = {
                    "received_at": received,
                    "status": alert.get("status"),
                    "alertname": alert.get("labels", {}).get("alertname"),
                    "severity": alert.get("labels", {}).get("severity"),
                    "labels": alert.get("labels", {}),
                    "summary": alert.get("annotations", {}).get("summary"),
                    "starts_at": alert.get("startsAt"),
                    "ends_at": alert.get("endsAt"),
                }
                f.write(json.dumps(record, ensure_ascii=False) + "\n")
                print(f"{received} [{record['status'].upper():8}] {record['alertname']}: {record['summary']}")

        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"ok")

    def do_GET(self):  # 상태 확인용
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"alert-sink ok")

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    print(f"alert-sink listening on :5001, writing to {LOG}")
    HTTPServer(("0.0.0.0", 5001), Handler).serve_forever()
