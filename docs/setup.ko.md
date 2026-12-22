# Pitwall 설치와 설정

[소개로 돌아가기](../README.ko.md)

## 설치

사용할 도구인 [Claude Code](https://docs.anthropic.com/en/docs/claude-code) 또는 [Codex CLI](https://github.com/openai/codex)를 먼저 설치하세요. 앱은 한국어와 영어를 지원합니다.

### Windows x64

[설치 스크립트](../install.ps1)를 확인한 뒤 PowerShell에서 실행하세요. 서명 검증에는 Windows OpenSSH 클라이언트 또는 OpenSSL 3가 포함된 Git for Windows가 필요합니다.

```powershell
irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
```

시작 메뉴에서 **Pitwall**을 엽니다. 실행 파일에 Authenticode 서명이 없으면 SmartScreen 경고가 표시될 수 있습니다.

<details>
<summary>명령 프롬프트에서 설치하기</summary>

[설치 파일](../install.cmd)을 내려받고 내용을 확인한 뒤 다운로드한 폴더에서 실행하세요.

```bat
curl.exe -fsSLo install.cmd https://raw.githubusercontent.com/lima1016/pitwall/main/install.cmd
type install.cmd
install.cmd
```

</details>

### macOS 미리보기

Apple Silicon과 macOS 12 이상이 필요합니다. 아직 Apple 공증을 받지 않았고 실제 Mac에서의 테스트가 제한적입니다. [설치 스크립트](../install.sh)를 확인하고 터미널에서 실행하세요.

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
- **Pitwall 업데이트**는 시작할 때와 이후 6시간마다 GitHub에서 확인합니다. 설정에서 자동 확인을 끌 수 있습니다.
- **Codex CLI 자동 업데이트**는 기본적으로 꺼져 있습니다. **설정 → 에이전트 및 계정 → Codex**에서 켜면 서버가 즉시, 이후 6시간마다 GitHub에서 정식 버전을 확인합니다. 새 버전이 있으면 Pitwall의 Codex 세션이 모두 끝난 뒤 `codex update`를 실행합니다. 이 명령을 지원하는 설치에서만 작동하며, 다른 앱과 함께 쓰는 Codex 서버가 재시작될 수 있습니다. 모델 선택은 유지됩니다.

### 업데이트와 삭제 방법

**설정 → 업데이트**에서 내려받고 재시작 전에 종료될 세션을 확인하세요. Windows에서는 [같은 릴리스](https://github.com/lima1016/pitwall/releases)의 `pitwall-windows-x64.zip`, `.sig`, `.sha256` 파일을 한 폴더에 둔 뒤 업데이트 화면에서 ZIP을 선택할 수도 있습니다.

재설치하거나 삭제하기 전에 Pitwall과 실행 중인 세션을 종료하세요.

- **Windows**에서는 **설정 → 앱 → Pitwall → 제거**를 선택하세요. 설정과 세션 기록은 남습니다.
- **macOS**에서는 `/Applications/pitwall.app/Contents/MacOS/pitwall init --uninstall`로 훅을 제거하고 응용 프로그램에서 앱을 삭제하세요.
