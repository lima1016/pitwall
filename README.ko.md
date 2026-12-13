<p align="center"><img src="app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_128.png" width="68" alt=""></p>
<h1 align="center">Pitwall</h1>
<p align="center"><strong>Claude Code와 Codex CLI를 한 화면에서 관리하세요.</strong><br>내 응답을 기다리는 세션을 찾고, 터미널을 옮겨 다니지 않고 답하세요.</p>
<p align="center"><a href="#설치">설치</a> · <a href="docs/setup.ko.md">연결 가이드</a> · <a href="README.md">English</a> · <a href="https://github.com/lima1016/pitwall/releases/latest">다운로드</a></p>

![보드에서 테스트 실행 요청을 확인하고 승인한 뒤 팀 채널을 여는 모습](docs/images/demo.gif)

*샘플 데이터로 촬영했습니다. 이미지를 누르면 크게 볼 수 있습니다.*

<table>
<tr>
  <td width="50%" valign="top">
    <a href="docs/images/split.png"><img src="docs/images/split.png" alt="분할 터미널"></a><br>
    <strong>분할 터미널</strong><br>Claude Code와 Codex를 최대 4개 창에서 나란히 봅니다.
  </td>
  <td width="50%" valign="top">
    <a href="docs/images/trees.png"><img src="docs/images/trees.png" alt="Git 워크트리"></a><br>
    <strong>Git 워크트리</strong><br>작업마다 폴더를 나누고 브랜치별 세션을 확인합니다.
  </td>
</tr>
<tr>
  <td width="50%" valign="top">
    <a href="docs/images/team.png"><img src="docs/images/team.png" alt="팀 채널"></a><br>
    <strong>팀 채널</strong><br>구현과 검토를 나눠 맡기고 한 채널에서 답을 확인합니다.
  </td>
  <td width="50%" valign="top">
    <a href="docs/images/approvals.png"><img src="docs/images/approvals.png" alt="승인함"></a><br>
    <strong>승인함</strong><br>여러 프로젝트의 명령을 검토하고 허용하거나 거부합니다.
  </td>
</tr>
<tr>
  <td width="50%" valign="top">
    <a href="docs/images/jira.png"><img src="docs/images/jira.png" alt="Jira"></a><br>
    <strong>Jira</strong><br>담당 이슈를 열어 요구 사항과 진행 상태를 확인합니다.
  </td>
  <td width="50%" valign="top">
    <a href="docs/images/dashboard.png"><img src="docs/images/dashboard.png" alt="대시보드"></a><br>
    <strong>대시보드</strong><br>자원 사용량과 삭제할 수 있는 캐시를 확인합니다.
  </td>
</tr>
</table>

## 설치

Claude Code 또는 Codex CLI를 먼저 설치하세요. [Windows](install.ps1)와 [macOS](install.sh) 설치 스크립트는 실행 전에 확인하세요.

**Windows x64 · PowerShell**

```powershell
irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
```

**macOS 12+ · Apple Silicon (미리보기, Apple 공증 전)**

```sh
curl -fsSL https://raw.githubusercontent.com/lima1016/pitwall/main/install.sh | sh
```

**설정 → 에이전트 및 계정**에서 도구를 연결하세요. Codex는 `/hooks`에서 승인한 뒤 새 세션을 시작하세요.

[첫 실행과 개인정보](docs/setup.ko.md) · [소스 빌드](docs/building.md) · [CLI](docs/cli.md) · [문제 신고](https://github.com/lima1016/pitwall/issues/new) · [MIT](LICENSE)
