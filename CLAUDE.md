# CLAUDE.md

pitwall: Claude Code 세션 여러 개를 한 화면에서 관리하는 로컬 관제탑. 오픈소스(MIT).

## 먼저 읽을 것
- `docs/DESIGN.md`에는 서버·앱 사이 약속(API, 이벤트, 파일 형식), 보안 규칙, 결정 기록, 아직 만들지 않은 기능의 설계만 둔다. 작업 전에 관련 장을 읽는다.
- 화면 동작은 `app/` 코드와 테스트가 기준이다. 화면 세부를 DESIGN.md에 적지 않는다.
- 약속이나 보안 규칙을 바꾸면 코드보다 먼저 `docs/DESIGN.md`를 고친다. 되돌리기 어렵거나 이유가 안 보이는 결정은 "결정 기록"에 한 줄(결정 한 문장, 이유 한 문장)만 남긴다. 바뀐 내용은 덧붙이지 말고 고쳐 쓴다.
- 기능별 설계 메모·작업 계획·측정 결과는 저장소에 커밋하지 않는다(필요하면 PR 설명에 적는다). 목업(`docs/mockups/`)은 아직 만들지 않은 기능 것만 두고, 구현해 머지하면 지운다.
- [확인 필요] 표시가 있는 부분은 추측으로 구현하지 않는다. 공식 문서를 확인하거나 사용자에게 묻는다.

## 작업 방식
- 마일스톤 단위로 진행한다 (M0 → M1 → …). 현재 마일스톤의 완료 기준을 넘는 기능을 미리 만들지 않는다.
- 기능마다: 테스트 먼저 → 구현 → `cargo fmt`, `cargo clippy -- -D warnings`, `cargo test` 통과 → 커밋.
  - `app/`을 고쳤으면 `app/`에서 `flutter analyze`(경고 0)와 `flutter test`도 통과해야 한다.
- 커밋은 작게, Conventional Commits 형식(`feat(core): …`, `fix(cli): …`).
- 브랜치 흐름: 기능 브랜치는 `develop`에서 따고, PR은 `develop`으로 보낸다. 로컬에서 `develop`을 띄워 확인한 뒤 `develop` → `main` PR로 올린다. `main`에 직접 PR을 보내지 않는다 (릴리스 태그는 `main`에서만). GitHub `main` 보호가 PR·CI 통과·`main-source` 체크(develop에서 온 PR만)를 요구하고 직접 push를 막는다.
- 마일스톤이 끝나면 완료 기준을 하나씩 확인한 결과를 요약해서 보고한다.

## 구조 규칙
- `crates/pitwall-core`: 도메인 로직. axum, HTTP 타입에 의존하지 않는다.
- `crates/pitwall-cli`: 실행 파일, 서버, CLI 명령.
- `app/`: Flutter 데스크톱 앱(Windows, M5). 유일한 UI 클라이언트다(브라우저 UI `web/`은 2026-12-02에 지웠다. 서버는 정적 파일을 내주지 않는다). 서버 API의 클라이언트일 뿐이고 Rust 코어를 직접 쓰지 않는다. API 타입·REST·WebSocket·`runtime.json` 읽기는 `app/lib/api/` 한 곳에 모은다. 토큰은 메모리에만 두고 로그·화면에 출력하지 않으며, `127.0.0.1`에만 접속한다 (`docs/DESIGN.md` 7.1). 예외는 앱 업데이트(`app/lib/update/`: `api.github.com` 확인, 사용자가 누를 때 릴리스 자산 내려받기) 하나뿐이다 (7장 7, M6.6, M6.8). 연결된 계정(GitHub·GitLab·Jira, M6.5)의 외부 접속은 앱이 아니라 서버가 등록된 주소로만 한다 (`docs/DESIGN.md` 7.3). 토큰은 Windows 자격 증명 관리자에만 둔다.
- 세션 상태 전환은 `pitwall-core/src/session/state.rs` 한 곳에서만 한다.
- 경로 처리는 `pitwall-core`의 경로 유틸을 거친다. Windows를 항상 고려한다.

## 절대 하지 말 것
- 사용자 실제 `~/.claude/settings.json`을 테스트나 개발 중에 직접 수정하지 않는다. 테스트는 임시 디렉터리를 쓴다.
- 서버를 `127.0.0.1` 외 주소에 바인딩하지 않는다.
- 권한 요청에 pitwall이 사용자 응답 없이 `allow`를 내보내는 코드를 만들지 않는다.
- `~/.claude/projects/**/*.jsonl` 같은 Claude Code 내부 파일 형식에 의존하지 않는다.
  - 예외 1: 세션 복원(`pitwall-core/src/restore/`, M6.3)은 [이어서 하기] 목록에 넣기 전에 `<projects>/*/<session_id>.jsonl` 파일이 **있는지만** 본다(내용은 읽지 않는다). 사용자 결정(2026-12-02, "읽는거로 바꿔 orca처럼"). `projects` 폴더를 못 찾거나 읽을 수 없으면 "모름"으로 보고 목록에서 빼지 않는다.
  - 예외 2: 디스크 정리(`pitwall-core/src/maintenance.rs`)는 Claude Code가 스스로 지우는 폴더(`docs/DESIGN.md` M6.9)의 파일 이름·크기·수정 시각만 보고 기간이 지난 파일을 지운다. 내용은 읽지 않는다. 폴더가 없거나 구조가 바뀌면 조용히 0으로 떨어져야 하고, 이 파일 때문에 다른 기능이 깨지면 안 된다.
  - 예외 3: 세션 기록(`pitwall-core/src/restore/history.rs`)은 pitwall 밖에서 시작한 세션도 [이어서 하기]로 열 수 있게 `<projects>/*/*.jsonl` **내용**을 읽는다(세션 id·폴더·브랜치·제목·첫 프롬프트만). 사용자 결정(2026-12-05, "Claude 기록 전체 (orca식 목록)"). 파일마다 읽는 양을 제한하고, 폴더가 없거나 형식이 바뀌면 조용히 빈 목록이다. 프롬프트 내용은 로그에 남기지 않는다. 다른 코드에서 이 내용을 읽지 않는다.
- 프롬프트 내용이나 도구 입력을 기본 로그에 남기지 않는다.

## 자주 쓰는 명령
```bash
cargo run -p pitwall-cli            # 서버 실행 (개발)
cargo test --workspace
cargo clippy --workspace -- -D warnings
cd app && flutter analyze           # Flutter 앱 정적 검사 (경고 0)
cd app && flutter test
cd app && flutter run -d windows    # 앱 실행 (개발, 서버는 따로 띄운다)
cd app && flutter build windows --release   # → app/build/windows/x64/runner/Release/
```
