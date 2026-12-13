"""잠금 파일과 워크플로의 고정 커밋을 공개 보안 공지와 비교한다."""
import json
import re
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

# 수정 버전이 없는 유지보수 중단 안내만 구분한다. 새 버전과 다른 공지는 다시 검토한다.
NOTICES = {
    ("crates.io", "chrono", "0.4.45", "RUSTSEC-2026-0543"),
    ("crates.io", "paste", "1.0.15", "RUSTSEC-2024-0436"),
}


def inspect_report(report):
    missing = {"Cargo.lock", "pubspec.lock"}
    failed = False
    for result in report["results"]:
        name = Path(result["source"]["path"]).name
        packages = result["packages"]
        if packages:
            missing.discard(name)
        print(f"{name} 패키지 {len(packages)}개 검사")
        for item in packages:
            package = item["package"]
            for advisory in item.get("vulnerabilities", []):
                entry = (package["ecosystem"], package["name"], package["version"], advisory["id"])
                if entry in NOTICES:
                    print("유지보수 중단 공지", *entry)
                else:
                    print("검토 필요", *entry)
                    failed = True
    if missing:
        raise ValueError(f"검사 누락 {missing}")
    return failed


def pinned_actions(text):
    commits = set()
    for ref in re.findall(r"(?m)^\s*(?:-\s*)?uses:\s*([^\s#]+)", text):
        # 같은 커밋의 재사용 워크플로는 아래 파일 순회에서 직접 검사한다.
        if re.fullmatch(r"\./\.github/workflows/[A-Za-z0-9_.-]+\.ya?ml", ref):
            continue
        sha = ref.rpartition("@")[2]
        if not re.fullmatch("[0-9a-f]{40}", sha):
            raise ValueError(f"고정되지 않은 작업 {ref}")
        commits.add(sha)
    return commits


def check_actions():
    commits = set()
    for path in Path(".github/workflows").glob("*.y*ml"):
        commits.update(pinned_actions(path.read_text(encoding="utf-8")))
    if not commits:
        raise ValueError("검사할 작업이 없습니다")
    ordered = sorted(commits)
    body = json.dumps({"queries": [{"commit": sha} for sha in ordered]}).encode()
    request = urllib.request.Request("https://api.osv.dev/v1/querybatch", body, {"Content-Type":"application/json"})
    with urllib.request.urlopen(request, timeout=45) as response:
        results = json.load(response)["results"]
    print(f"GitHub Actions 커밋 {len(ordered)}개 검사")
    failed = False
    for sha, result in zip(ordered, results, strict=True):
        if result.get("vulns") or result.get("next_page_token"):
            print("검토 필요", sha, [v["id"] for v in result.get("vulns", [])])
            failed = True
    return failed


def main(scanner):
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "report.json"
        proc = subprocess.run([scanner, "scan", "source", "--all-packages",
                               "-L", "Cargo.lock", "-L", "app/pubspec.lock",
                               "--format", "json", "--output-file", str(path)])
        if proc.returncode not in (0, 1):
            raise SystemExit(proc.returncode)
        failed = inspect_report(json.loads(path.read_text(encoding="utf-8")))
    return check_actions() or failed


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
