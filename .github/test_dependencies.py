"""의존성 검사 결과의 누락과 예외 범위를 확인한다."""
import unittest
from unittest.mock import patch

from dependencies import inspect_report, pinned_actions


class Review(unittest.TestCase):
    def test_missing_lock(self):
        with self.assertRaises(ValueError):
            inspect_report({"results": []})

    @patch("builtins.print")
    def test_known_notices_only(self, _output):
        report = {"results": [
            {"source":{"path":path}, "packages":[{"package":{"name":"chrono","version":"0.4.45","ecosystem":"crates.io"},
             "vulnerabilities":[{"id":"RUSTSEC-2026-0543"}]}]} for path in ["Cargo.lock","app/pubspec.lock"]
        ]}
        self.assertFalse(inspect_report(report))
        report["results"][0]["packages"][0]["vulnerabilities"].append({"id":"NEW"})
        self.assertTrue(inspect_report(report))

    def test_local_workflow(self):
        self.assertEqual(pinned_actions("    uses: ./.github/workflows/dependencies.yml"), set())

    def test_action_ref(self):
        with self.assertRaises(ValueError):
            pinned_actions("  - uses: actions/checkout@main")
        sha = "a"*40
        self.assertEqual(pinned_actions("    uses: owner/repo@" + sha + " # 버전"), {sha})


if __name__ == "__main__":
    unittest.main()
