"""개발용 Jira Cloud · GitLab 모의 서버. 진짜 계정·토큰 없이 Jira 화면·알림과 연결된 계정을 시험한다.

실행:   python scripts/mock-accounts/mock_server.py [--port 47110]
연결:   powershell -File scripts/mock-accounts/connect.ps1 [-Port 47110]
        (dev pitwall 서버에 Jira(cloud)·GitLab 계정을 http://127.0.0.1:<port>, allow_insecure로 붙인다)

- 127.0.0.1에만 뜬다. 토큰은 아무거나 받는다(확인하지 않는다).
- 데이터는 메모리에만 있다: 상태 바꾸기·담당자·댓글은 끄면 사라진다.
- 검색은 JQL을 해석하지 않는다. 알림 확인용 검색(담당자 바뀜·멘션)만 따로 알아보고, 나머지는 이슈 전부를 준다.
- Jira 알림 시험: pitwall은 처음 확인 때 있던 것은 알리지 않는다. 새 알림을 만들려면
  `curl -X POST http://127.0.0.1:47110/_mock/notify` (방금 나에게 할당 1건 + 나를 부른 댓글 1건). 1분 안에 앱에 뜬다.
"""

import argparse
import json
import re
import threading
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

KST = timezone(timedelta(hours=9))
START = datetime.now(KST)


def jtime(dt):
    """Jira 시각 형식 `2026-12-06T00:10:00.000+0900`."""
    return dt.strftime("%Y-%m-%dT%H:%M:%S.000%z")


ME = {"accountId": "me-001", "displayName": "나 (모의)", "emailAddress": "tester@example.com", "active": True}
USERS = [
    ME,
    {"accountId": "u-002", "displayName": "이서연", "active": True},
    {"accountId": "u-003", "displayName": "박지훈", "active": True},
    {"accountId": "u-004", "displayName": "최유나", "active": True},
]
USER_BY_ID = {u["accountId"]: u for u in USERS}

STATUS = {
    "todo": {"id": "1", "name": "할 일", "statusCategory": {"key": "new"}},
    "prog": {"id": "3", "name": "진행 중", "statusCategory": {"key": "indeterminate"}},
    "review": {"id": "4", "name": "검토 중", "statusCategory": {"key": "indeterminate"}},
    "done": {"id": "5", "name": "완료", "statusCategory": {"key": "done"}},
}
TRANSITIONS = [
    {"id": "11", "name": "할 일로", "to": STATUS["todo"]},
    {"id": "21", "name": "진행 시작", "to": STATUS["prog"]},
    {"id": "31", "name": "검토 요청", "to": STATUS["review"]},
    {"id": "41", "name": "완료", "to": STATUS["done"]},
]
TYPES = {
    "task": {"id": "10001", "name": "작업"},
    "bug": {"id": "10002", "name": "버그"},
    "story": {"id": "10003", "name": "스토리"},
    "epic": {"id": "10000", "name": "에픽"},
}
PRIO = {
    "high": {"id": "2", "name": "High"},
    "med": {"id": "3", "name": "Medium"},
    "low": {"id": "4", "name": "Low"},
}

EPIC = {"key": "PW-100", "fields": {"summary": "인증 개편", "issuetype": TYPES["epic"]}}

DESC_LOGIN = (
    "<h2>배경</h2><p>토큰이 만료되면 지금은 빈 화면이 뜬다.</p>"
    "<h2>할 일</h2><ul><li>401 받으면 로그인 안내</li><li>안내에서 바로 다시 로그인</li></ul>"
    "<p>참고: <code>auth/session.ts</code></p>"
)


def issue(key, summary, status, typ, prio, assignee, reporter, due=None, parent=True, desc="", minutes_ago=30):
    return {
        "id": str(10000 + int(key.split("-")[1])),
        "key": key,
        "fields": {
            "summary": summary,
            "status": STATUS[status],
            "issuetype": TYPES[typ],
            "priority": PRIO[prio] if prio else None,
            "assignee": USER_BY_ID.get(assignee),
            "reporter": USER_BY_ID.get(reporter),
            "created": jtime(START - timedelta(days=3)),
            "updated": jtime(START - timedelta(minutes=minutes_ago)),
            "duedate": due,
            "parent": EPIC if parent else None,
            "labels": [],
        },
        "_desc": desc,
    }


TODAY = START.date()
ISSUES = [
    issue("PW-142", "로그인 화면에서 토큰 만료 시 다시 로그인 안내 띄우기", "prog", "task", "high", "me-001", "u-002",
          due=str(TODAY - timedelta(days=1)), desc=DESC_LOGIN, minutes_ago=5),
    issue("PW-143", "세션 목록이 많을 때 스크롤이 끊기는 문제", "todo", "bug", "med", "me-001", "u-003",
          due=str(TODAY + timedelta(days=3)), desc="<p>세션 30개 이상에서 스크롤이 끊긴다.</p><ul><li>재현: 세션 40개</li></ul>"),
    issue("PW-144", "알림 말풍선 펫 위로 옮기기", "review", "story", "med", "me-001", "u-004", minutes_ago=60),
    issue("PW-145", "Jira 상세 칸 정리", "done", "story", "low", "me-001", "u-002", minutes_ago=600),
    issue("PW-146", "디스크 정리 기간 고르기", "todo", "task", None, "u-002", "me-001", parent=False),
    issue("PW-147", "업데이트 실패 원인 남기기", "prog", "bug", "high", "u-003", "u-002"),
    issue("PW-148", "설정 창 개발자 칸 문구 다듬기", "todo", "task", "low", None, "u-004", parent=False),
]
BY_KEY = {i["key"]: i for i in ISSUES}

COMMENTS = {
    "PW-142": [
        {"id": "9001", "author": USER_BY_ID["u-002"], "body": "디자인은 지난주 시안 B로 가요.", "created": jtime(START - timedelta(hours=2))},
        # 나를 부른 댓글: 켤 때 방금 생긴 것으로 잡혀 멘션 알림이 된다.
        {"id": "9002", "author": USER_BY_ID["u-003"], "body": "[~accountid:me-001] 401 말고 403도 같이 볼까요?",
         "created": jtime(START - timedelta(minutes=1))},
    ],
    "PW-143": [
        {"id": "9003", "author": USER_BY_ID["u-003"], "body": "40개에서 재현됩니다.", "created": jtime(START - timedelta(hours=5))},
    ],
}
LOCK = threading.Lock()
NEXT_COMMENT = [9100]

# 담당자가 나로 바뀐 기록: (이슈 키, 시각, 바꾼 사람 id).
ASSIGNED = [("PW-144", jtime(START - timedelta(minutes=1)), "u-004")]
NOTIFY_ROUND = [0]


def make_events():
    """방금 나에게 할당 1건 + 나를 부른 댓글 1건 (돌아가며 다른 이슈)."""
    with LOCK:
        NOTIFY_ROUND[0] += 1
        r = NOTIFY_ROUND[0]
        now = jtime(datetime.now(KST))
        a = ISSUES[(r * 2) % len(ISSUES)]
        a["fields"]["assignee"] = ME
        a["fields"]["updated"] = now
        ASSIGNED.append((a["key"], now, "u-002"))
        c = ISSUES[(r * 2 + 1) % len(ISSUES)]
        NEXT_COMMENT[0] += 1
        COMMENTS.setdefault(c["key"], []).append({
            "id": str(NEXT_COMMENT[0]), "author": USER_BY_ID["u-003"],
            "body": "[~accountid:me-001] 확인 부탁드려요 (%d)" % r, "created": now,
        })
        c["fields"]["updated"] = now
        return {"assigned": a["key"], "mentioned": c["key"]}


def rendered(text):
    """댓글 원문 → 화면용 HTML(멘션 표시는 이름으로)."""
    def name(m):
        u = USER_BY_ID.get(m.group(1))
        return "@" + (u["displayName"] if u else m.group(1))
    return "<p>" + re.sub(r"\[~accountid:([^\]]+)\]", name, text) + "</p>"


def public(i, changelog=False):
    out = {"id": i["id"], "key": i["key"], "fields": i["fields"]}
    if changelog:
        out["changelog"] = {"histories": []}
    return out


def search(q):
    jql = q.get("jql", [""])[0]
    max_results = int(q.get("maxResults", ["50"])[0] or 50)
    changelog = "changelog" in q.get("expand", [""])[0]
    if "CHANGED TO" in jql:
        # 알림: 담당자가 나로 바뀐 이슈와 그 변경 기록.
        found = []
        with LOCK:
            for key in dict.fromkeys(k for k, _, _ in ASSIGNED):
                x = public(BY_KEY[key])
                x["changelog"] = {"histories": [
                    {"created": at, "author": USER_BY_ID[who], "items": [{"field": "assignee", "to": "me-001"}]}
                    for k, at, who in ASSIGNED if k == key
                ]}
                found.append(x)
    elif "comment ~" in jql:
        with LOCK:
            found = [public(BY_KEY[k]) for k, cs in COMMENTS.items() if any("[~accountid:me-001]" in c["body"] for c in cs)]
    else:
        found = [public(i, changelog) for i in ISSUES]
    page = found[:max_results] if max_results else []
    return {"issues": page, "isLast": True, "startAt": 0, "total": len(found), "maxResults": max_results}


class Handler(BaseHTTPRequestHandler):
    server_version = "pitwall-mock/1"

    def log_message(self, fmt, *args):  # 조용히: 요청 줄만
        print("%s %s" % (self.command, self.path.split("?")[0]))

    def send(self, code, body=None):
        data = b"" if body is None else json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if data:
            self.wfile.write(data)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        try:
            return json.loads(raw or b"{}")
        except ValueError:
            return {}

    def do_GET(self):
        u = urlparse(self.path)
        p, q = u.path.rstrip("/"), parse_qs(u.query)
        # GitLab
        if p == "/api/v4/user":
            return self.send(200, {"id": 7, "username": "tester", "name": "모의 GitLab", "state": "active"})
        # Jira
        if p in ("/rest/api/3/myself", "/rest/api/2/myself"):
            return self.send(200, ME)
        if p in ("/rest/api/2/search/jql", "/rest/api/2/search"):
            return self.send(200, search(q))
        m = re.fullmatch(r"/rest/api/2/issue/([A-Z]+-\d+)", p)
        if m:
            i = BY_KEY.get(m.group(1))
            if not i:
                return self.send(404, {"errorMessages": ["Issue does not exist"]})
            out = public(i)
            out["fields"] = dict(i["fields"], description=re.sub("<[^>]+>", " ", i["_desc"]).strip() or None)
            out["renderedFields"] = {"description": i["_desc"]}
            return self.send(200, out)
        m = re.fullmatch(r"/rest/api/2/issue/([A-Z]+-\d+)/comment", p)
        if m:
            with LOCK:
                cs = list(COMMENTS.get(m.group(1), []))
            cs.sort(key=lambda c: c["created"], reverse=True)
            mx = int(q.get("maxResults", ["50"])[0])
            out = [dict(c, renderedBody=rendered(c["body"])) for c in cs[:mx]]
            return self.send(200, {"comments": out, "total": len(cs), "startAt": 0, "maxResults": mx})
        if re.fullmatch(r"/rest/api/2/issue/[A-Z]+-\d+/transitions", p):
            return self.send(200, {"transitions": TRANSITIONS})
        if p in ("/rest/api/2/user/assignable/search", "/rest/api/2/user/viewissue/search"):
            word = (q.get("query") or q.get("username") or [""])[0].lower()
            return self.send(200, [x for x in USERS if word in x["displayName"].lower()])
        if p == "/rest/api/2/filter/favourite":
            return self.send(200, [
                {"id": "100", "name": "내 진행 중", "jql": "assignee = currentUser() AND statusCategory = 'In Progress'"},
                {"id": "101", "name": "이번 주 마감", "jql": "duedate <= endOfWeek()"},
            ])
        if p == "/rest/api/2/project/search":
            return self.send(200, {"values": [{"key": "PW", "name": "pitwall"}], "isLast": True})
        if p == "/rest/api/2/project":
            return self.send(200, [{"key": "PW", "name": "pitwall"}])
        if p == "/rest/api/2/status":
            return self.send(200, list(STATUS.values()))
        if p == "/rest/api/2/issuetype":
            return self.send(200, list(TYPES.values()))
        if p == "/rest/api/2/priority/search":
            return self.send(200, {"values": list(PRIO.values()), "isLast": True})
        if p == "/rest/api/2/priority":
            return self.send(200, list(PRIO.values()))
        if p == "/rest/api/2/field":
            return self.send(200, [{"id": "customfield_10021", "name": "Flagged"}, {"id": "summary", "name": "Summary"}])
        board = {"id": 1, "name": "pitwall 보드", "type": "scrum", "location": {"projectKey": "PW"}}
        if p == "/rest/agile/1.0/board":
            return self.send(200, {"values": [board], "isLast": True})
        if p == "/rest/agile/1.0/board/1":
            return self.send(200, board)
        if p == "/rest/agile/1.0/board/1/sprint":
            return self.send(200, {"values": [{
                "id": 10, "name": "Sprint 12", "state": "active",
                "startDate": jtime(START - timedelta(days=4)), "endDate": jtime(START + timedelta(days=10)),
            }]})
        if p == "/rest/agile/1.0/board/1/configuration":
            return self.send(200, {"filter": {"id": "100"}})
        return self.send(404, {"errorMessages": ["mock: " + p]})

    def do_POST(self):
        p = urlparse(self.path).path.rstrip("/")
        if p == "/_mock/notify":
            return self.send(200, make_events())
        m = re.fullmatch(r"/rest/api/2/issue/([A-Z]+-\d+)/comment", p)
        if m and m.group(1) in BY_KEY:
            with LOCK:
                NEXT_COMMENT[0] += 1
                c = {"id": str(NEXT_COMMENT[0]), "author": ME, "body": self.body().get("body", ""),
                     "created": jtime(datetime.now(KST))}
                COMMENTS.setdefault(m.group(1), []).append(c)
            return self.send(201, dict(c, renderedBody=rendered(c["body"])))
        m = re.fullmatch(r"/rest/api/2/issue/([A-Z]+-\d+)/transitions", p)
        if m and m.group(1) in BY_KEY:
            tid = (self.body().get("transition") or {}).get("id")
            t = next((t for t in TRANSITIONS if t["id"] == str(tid)), None)
            if not t:
                return self.send(400, {"errorMessages": ["bad transition"]})
            with LOCK:
                BY_KEY[m.group(1)]["fields"]["status"] = t["to"]
                BY_KEY[m.group(1)]["fields"]["updated"] = jtime(datetime.now(KST))
            return self.send(204)
        return self.send(404, {"errorMessages": ["mock: " + p]})

    def do_PUT(self):
        p = urlparse(self.path).path.rstrip("/")
        m = re.fullmatch(r"/rest/api/2/issue/([A-Z]+-\d+)/assignee", p)
        if m and m.group(1) in BY_KEY:
            b = self.body()
            uid = b.get("accountId") or b.get("name")
            with LOCK:
                BY_KEY[m.group(1)]["fields"]["assignee"] = USER_BY_ID.get(uid)
            return self.send(204)
        return self.send(404, {"errorMessages": ["mock: " + p]})


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=47110)
    a = ap.parse_args()
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), Handler)
    print("pitwall mock Jira/GitLab: http://127.0.0.1:%d" % a.port)
    srv.serve_forever()


if __name__ == "__main__":
    main()
