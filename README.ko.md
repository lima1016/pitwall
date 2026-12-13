<p align="center">
  <img src="app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_128.png" width="80" alt="">
</p>
<h1 align="center">Pitwall</h1>
<p align="center">
  <strong>Claude Code와 Codex CLI 세션을 한 화면에서 관리하세요.</strong><br>
  여러 프로젝트에서 내 응답을 기다리는 세션을 찾고, 터미널을 옮겨 다니지 않고 권한 요청에 답할 수 있습니다.
</p>
<p align="center">
  <a href="#설치">설치</a> · <a href="#첫-세션-연결">첫 세션 연결</a> · <a href="https://github.com/lima1016/pitwall/releases/latest">릴리스</a> · <a href="README.md">English</a>
</p>
<p align="center">Windows x64 · Apple Silicon macOS 미리보기 · MIT</p>

![Windows에서 프로젝트별 세션과 권한 요청, 팀 채널, Jira를 함께 보는 모습](docs/images/demo.gif)

코드 변경 사항을 검토하는 동안 다른 프로젝트에서 명령 실행 승인을 요청했습니다. **나를 기다림**을 열고 **승인함**에서 명령을 확인한 뒤 답하세요. 보고 있던 터미널은 그대로 유지됩니다.

## 이런 작업에 쓸 수 있습니다

| 하고 싶은 일 | Pitwall 사용법 |
| --- | --- |
| 기존 IDE 터미널 계속 쓰기 | 훅을 연결하면 프로젝트별 세션 상태를 보고 데스크톱 알림을 받을 수 있습니다. |
| 두 작업을 동시에 진행하기 | Git 워크트리를 따로 만들어 세션을 시작하세요. 터미널은 최대 4개까지 나란히 볼 수 있습니다. |
| 여러 세션에 일 나누기 | Claude Code나 Codex로 팀을 만들고 팀원별 작업 폴더를 지정하세요. 채널에서 수신자를 선택하고 팀 구성도 저장할 수 있습니다. |
| 어제 하던 작업 이어가기 | 지난 대화를 열거나 같은 프로젝트에서 새 세션을 시작하세요. |
| 작업 마무리하기 | 대시보드에서 디스크 사용량과 정리 대상을 확인하고 병합한 워크트리를 삭제하세요. |

<details>
<summary>디스크 사용량 대시보드 보기</summary>

![디스크 사용량과 정리 대상을 보여 주는 대시보드](docs/images/dashboard.png)

</details>

## 설치

사용할 도구인 [Claude Code](https://docs.anthropic.com/en/docs/claude-code) 또는 [Codex CLI](https://github.com/openai/codex)를 먼저 설치하세요. 앱은 한국어와 영어를 지원합니다.

### Windows x64

[설치 스크립트](install.ps1)를 확인한 뒤 PowerShell에서 실행하세요. 서명 검증에는 Windows OpenSSH 클라이언트 또는 OpenSSL 3가 포함된 Git for Windows가 필요합니다.

```powershell
irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
```

시작 메뉴에서 **Pitwall**을 엽니다. 실행 파일에 Authenticode 서명이 없으면 SmartScreen 경고가 표시될 수 있습니다.

<details>
<summary>명령 프롬프트에서 설치하기</summary>

[설치 파일](install.cmd)을 내려받고 내용을 확인한 뒤 다운로드한 폴더에서 실행하세요.

```bat
curl.exe -fsSLo install.cmd https://raw.githubusercontent.com/lima1016/pitwall/main/install.cmd
type install.cmd
install.cmd
```

</details>

### macOS 미리보기

Apple Silicon과 macOS 12 이상이 필요합니다. 아직 Apple 공증을 받지 않았고 실제 Mac에서의 테스트가 제한적입니다. [설치 스크립트](install.sh)를 확인하고 터미널에서 실행하세요.

```sh
curl -fsSL https://raw.githubusercontent.com/lima1016/pitwall/main/install.sh | sh
```

응용 프로그램에서 **pitwall**을 엽니다. 두 플랫폼 모두 설치할 때 배포 파일의 SHA-256 체크섬과 Ed25519 서명을 검증합니다.

## 첫 세션 연결

1. **설정 → 에이전트 및 계정**에서 사용할 도구를 선택하고 훅 변경 사항을 확인하세요. 설정 파일은 변경 전에 백업됩니다.
2. Codex는 CLI에서 `/hooks`를 실행하거나 데스크톱 앱에서 **Settings → Hooks**를 열어 Pitwall 항목을 확인하고 승인하세요.
3. 평소 쓰는 터미널에서 **새 세션**을 열고 예제 프로젝트를 요약해 달라고 요청하세요. 보드에 프로젝트가 나타납니다. Pitwall에서 터미널 출력까지 보고 직접 입력하려면 앱의 **+**로 세션을 시작하세요.

세션이 보이지 않으면 설정에서 연결 상태를 확인하고 CLI를 다시 시작하세요. Codex 팀에서 메시지를 받으려면 훅 승인이 필요합니다.

## 내 데이터와 권한

Pitwall 서버는 내 컴퓨터의 `127.0.0.1`에서만 실행되고 토큰으로 접근을 제한합니다. Pitwall은 사용 통계를 수집하지 않습니다. 각 CLI는 해당 서비스 제공자와 계속 통신합니다.

- **권한 요청**은 승인함에서 직접 검토합니다. Codex 자동 검토 등 각 CLI의 승인 설정도 적용됩니다.
- **GitHub와 Jira**는 선택 사항입니다. 토큰은 Windows 자격 증명 관리자 또는 macOS 키체인에 보관합니다.
- **업데이트**는 시작할 때와 이후 6시간마다 GitHub에서 확인합니다. 설정에서 자동 확인을 끌 수 있습니다.

<details>
<summary><strong>업데이트와 삭제 방법</strong></summary>

**설정 → 업데이트**에서 내려받고 재시작 전에 종료될 세션을 확인하세요. Windows에서는 [같은 릴리스](https://github.com/lima1016/pitwall/releases)의 `pitwall-windows-x64.zip`, `.sig`, `.sha256` 파일을 한 폴더에 둔 뒤 업데이트 화면에서 ZIP을 선택할 수도 있습니다.

재설치하거나 삭제하기 전에 Pitwall과 실행 중인 세션을 종료하세요.

- **Windows**에서는 **설정 → 앱 → Pitwall → 제거**를 선택하세요. 설정과 세션 기록은 남습니다.
- **macOS**에서는 `/Applications/pitwall.app/Contents/MacOS/pitwall init --uninstall`로 훅을 제거하고 응용 프로그램에서 앱을 삭제하세요.

</details>

## 개발자 안내

[소스 빌드](docs/building.md) · [CLI 사용법](docs/cli.md) · [설계 문서](docs/DESIGN.md) · [로드맵](https://github.com/lima1016/pitwall/milestones)

[문제 신고](https://github.com/lima1016/pitwall/issues/new) 시 운영체제, Pitwall과 CLI 버전, 재현 방법을 적어 주세요. 화면과 로그에 포함된 개인 경로, 프롬프트, 인증 정보는 지워 주세요.

[MIT 라이선스](LICENSE). Pitwall은 Anthropic 및 OpenAI와 제휴 관계가 없는 독립 프로젝트입니다.
