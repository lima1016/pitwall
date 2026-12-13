"""의존성 검사 결과의 누락과 예외 범위를 확인한다."""
import unittest
from unittest.mock import patch

from dependencies import inspect_report, pinned_actions


class Review(unittest.TestCase):
    def test_missing_lock(self):
        with self.assertRaises(ValueError):
            inspect_report({"results": []})

    @patch("builtins.print")
    def test_former_notices_fail(self, _output):
        item = {"package": {"ecosystem": "crates.io"}}
        report = {"results": [
            {"source": {"path": "Cargo.lock"}, "packages": [item]},
            {"source": {"path": "app/pubspec.lock"}, "packages": [{"package": {}}]},
        ]}
        self.assertFalse(inspect_report(report))
        for name, version, advisory in [
            ("chrono", "0.4.45", "RUSTSEC-2026-0543"),
            ("paste", "1.0.15", "RUSTSEC-2024-0436"),
        ]:
            with self.subTest(name=name):
                item["package"].update(name=name, version=version)
                item["vulnerabilities"] = [{"id": advisory}]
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
