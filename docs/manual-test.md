# 수동 확인 체크리스트

마일스톤마다 자동 테스트로 확인하기 어려운 항목을 적는다.

## M0. 저장소 골격

- [ ] `cd web && npm ci && npm run build`
- [ ] `cargo run -p pitwall-cli` 실행 시 `pitwall: http://127.0.0.1:7311/` 출력
- [ ] 브라우저에서 `http://127.0.0.1:7311/` 접속 시 "pitwall" 제목이 있는 페이지가 보인다
- [ ] `http://127.0.0.1:7311/아무경로` 도 같은 페이지 (SPA fallback)
- [ ] 다른 PC나 `http://<내 LAN IP>:7311/` 로는 접속되지 않는다 (127.0.0.1 전용)
- [ ] `web/dist` 없이 빌드하면 "Web UI is not built yet" 안내 페이지가 보인다
- [ ] Ctrl+C로 서버가 정상 종료된다

## M1. hook 수신 + 읽기 전용 보드

실제 `~/.claude/settings.json`을 건드리지 않고 확인하는 방법:

```bash
export PITWALL_HOME=/tmp/pitwall-test            # 임시 데이터 폴더
pitwall init --settings /tmp/pitwall-test/claude-settings.json --yes
pitwall serve
claude --settings /tmp/pitwall-test/claude-settings.json   # 다른 터미널에서 (PITWALL_HOME도 같이)
```

- [x] `pitwall init`을 두 번 실행하면 두 번째는 "No changes needed"
- [x] `pitwall init --uninstall` 후 기존 hook만 남는다
- [x] 서로 다른 폴더에서 띄운 claude 세션 3개가 보드에 나타난다
- [x] 작업 중 → 권한 요청(또는 입력 대기) → 대기/종료가 실시간으로 바뀐다
- [x] 권한 요청 카드가 강조되고 "나를 기다리는 세션"에 나타난다
- [x] 등록하지 않은 폴더의 세션은 "미분류", 카드에서 바로 등록할 수 있다
- [x] 한국어/English 전환이 되고 새로고침 후에도 유지된다
- [x] 서버를 끈 상태(runtime.json이 남아 있어도)에서 claude가 평소처럼 동작한다
- [x] 브라우저 주소창에서 `#token=`이 사라진다
- [x] 토큰 없이 `/api/sessions` 호출 시 401

## M2. owned 세션 (PTY)

- [x] 상황판에서 [+ 새 세션]으로 프로젝트/작업 위치/첫 지시를 고르면 실행될 명령 미리보기가 보인다
- [x] 메인 폴더 선택 시 "다른 세션이 같은 파일을 고칠 수 있다" 경고가 보인다
- [x] 세션을 만들면 실제 claude 프로세스가 PTY로 뜨고, 큰 화면에 xterm.js 터미널이 보인다
- [x] 터미널에 입력한 키가 실제로 claude에 전달된다 (화살표로 메뉴 이동, Enter로 선택 확인)
- [x] 브라우저를 새로고침해도 접속 토큰이 유지되고(세션당 sessionStorage) 터미널 화면이 복원된다
- [x] [세션 중지]를 누르면 확인 후 프로세스가 끝나고 상태가 "중지됨"으로 바뀐다
- [x] Windows에서 전체 흐름이 동작한다 (ConPTY 시작 질의 처리 포함)
- [ ] 새 worktree로 세션을 만드는 경로는 코드/단위 테스트로만 확인했고 실제 claude로는 아직 안 해봄

## M3. 승인과 알림

- [x] `pitwall init`을 실제 `~/.claude/settings.json`에 적용해도 다른 도구(예: Orca)가 등록한 기존 hook이 그대로 남는다 (백업·병합·복원 실측 확인)
- [x] hook 연동(SessionStart/UserPromptSubmit/PreToolUse/Stop) 은 실제 설정 파일로 실제 claude를 띄웠을 때도 정상 동작한다
- [ ] **실제 `PermissionRequest` 승인/거부 왕복은 확인하지 못했다.** 이 환경의 Claude Code 계정은 정책 관리(policy-limits.json)가 적용돼 있어 Bash/Write 같은 일반적인 도구 호출이 권한 질문 없이 자동 승인됐다 (계정/정책에 의존하는 현상으로 보이며 pitwall과 무관해 보인다). 따라서 보드의 [허용]/[거부] 버튼, 50초 타임아웃 후 터미널로 넘어가는 동작, 터미널에서 먼저 답했을 때의 정리 동작은 자동 테스트(oneshot 대기/타임아웃/정리, "응답 없으면 허용 없음" 불변식)와 코드 리뷰로만 확인했다. 권한 질문이 실제로 뜨는 계정/프로젝트 설정에서 다시 확인이 필요하다
- [x] 보드에서 결정 없이 자동으로 허용하는 코드 경로가 없다 (`Decision::Allow`는 `answer_permission` REST 핸들러 한 곳에서만 생성됨, grep으로 확인)
- [ ] 브라우저 알림(Notification API), 탭 제목 `(N) pitwall` 배지는 코드 리뷰와 유닛 테스트로만 확인, 실제 브라우저 알림 권한 요청/수신은 미확인
- [ ] 키보드 단축키(j/k/a/d)가 실제 한글 IME 상태에서도 동작하는지는 미확인

## M6.6 앱 안 업데이트와 이미지 붙여넣기

설치 스크립트로 깐 설치본에서 확인한다.

- [ ] 이미지를 복사하고 앱 터미널(claude 실행 중)에서 `Alt+V` → `[Image #1]`이 생긴다
- [ ] 같은 상태에서 `Ctrl+V`도 `[Image #1]`이 생긴다. 텍스트를 복사했을 때 `Ctrl+V`는 텍스트를 붙인다
- [ ] 다음 릴리스가 나오면 앱 시작 5초쯤 뒤 상단 바에 "vX.Y.Z 업데이트" 알약이 뜬다
- [ ] 알약 → 확인창(실행 중 세션이 있으면 "세션 N개가 끝납니다") → [업데이트] → 설치 창이 열리고 끝나면 앱이 다시 켜진다
- [ ] 설정 → 일반에서 자동 확인을 끄고 다시 켜면 알약이 뜨지 않는다. [지금 확인]은 그래도 동작한다
- [ ] 업데이트 뒤 바탕화면 바로가기를 지워 두었다면 되살아나지 않는다
