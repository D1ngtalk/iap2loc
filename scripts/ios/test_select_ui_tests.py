import difflib
import importlib.util
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock
from types import SimpleNamespace

spec = importlib.util.spec_from_file_location("selection", Path(__file__).with_name("select-ui-tests.py"))
selection = importlib.util.module_from_spec(spec)
spec.loader.exec_module(selection)
SOURCE = (selection.ROOT / selection.TEST_FILE).read_text(encoding="utf-8")


class SelectionTests(unittest.TestCase):
    def test_focused_selection_rejects_unknown_and_empty_cases(self):
        for names in [",", "testNotImplemented"]:
            with self.assertRaises(ValueError):
                selection.focused_plan(selection.select([], SOURCE), SOURCE, names)

    def test_focused_diagnosis_keeps_exact_cases_and_evidence(self):
        plan = selection.focused_plan(selection.select([], SOURCE), SOURCE, "testFullFormRandomRangesRemainAvailable")
        self.assertEqual(plan["selected_tests"], ["testFullFormRandomRangesRemainAvailable"])
        self.assertEqual(plan["screenshot_tests"], plan["selected_tests"])
        self.assertEqual(plan["scope"], "selected")
    def test_console_changes_exclude_unrelated_screens(self):
        plan = selection.select(["ios/iap2loc/UI/LocationQuickControls.swift"], SOURCE)
        self.assertTrue(selection.QUICK <= set(plan["selected_tests"]))
        self.assertNotIn("testLogsAndSettings", plan["selected_tests"])
        self.assertNotIn("testOnboardingLight", plan["selected_tests"])
        self.assertNotIn("testAppearancePersistence", plan["selected_tests"])

    def test_guide_changes_select_both_themes_only(self):
        plan = selection.select(["ios/iap2loc/UI/OnboardingView.swift"], SOURCE)
        self.assertEqual(set(plan["selected_tests"]), selection.GUIDE | selection.DISCLAIMER)
        self.assertEqual(set(plan["screenshot_tests"]), selection.GUIDE | selection.DISCLAIMER)

    def test_bundling_disclaimer_does_not_select_unrelated_ui(self):
        patch = '+          - "Resources"\n+      - path: iap2loc/Resources\n+        buildPhase: resources\n'
        plan = selection.select(["ios/project.yml", "ios/iap2loc/Resources/disclaimer.md"], SOURCE,
                                project_patch=patch)
        self.assertEqual(set(plan["selected_tests"]), selection.DISCLAIMER | selection.GUIDE |
                         {"testFirstOnboardingCompletionAllowsImmediateMapPicking"})
        changed_build = patch + '+        SWIFT_VERSION: "6"\n'
        broad = selection.select(["ios/project.yml"], SOURCE, project_patch=changed_build)
        self.assertTrue(broad["run_all_ui"])

    def test_shared_or_unknown_ui_selects_all(self):
        for path in ["ios/iap2loc/UI/NewScreen.swift",
                     "ios/project.yml", "ios/iap2loc/Info.plist"]:
            plan = selection.select([path], SOURCE)
            self.assertEqual(len(plan["selected_tests"]), plan["available_count"], path)

    def test_non_ui_changes_need_no_ui_cases(self):
        plan = selection.select(["Protocol/Nmea.cs", "ios/iap2locTests/MapDatumTests.swift",
                                 ".github/workflows/ios.yml", "scripts/ios/select-ui-tests.py"], SOURCE)
        self.assertEqual(plan["selected_tests"], [])

    def test_dependency_map_stays_in_sync_with_real_test_names(self):
        available = set(selection.methods(SOURCE))
        for names in selection.DEPENDENCIES.values():
            self.assertFalse(names - available, names - available)

    def test_changed_helper_includes_transitive_callers_only(self):
        before = """class Cases {
    private func helper() { print(1) }
    private func intermediate() { helper() }
    func testChanged() { intermediate() }
    func testOther() { print(2) }
}
"""
        after = before.replace("print(1)", "print(3)")
        patch = "".join(difflib.unified_diff(before.splitlines(True), after.splitlines(True), n=0))
        plan = selection.select([selection.TEST_FILE], after, before, patch)
        self.assertEqual(plan["selected_tests"], ["testChanged"])

    def test_new_test_is_selected(self):
        before = "class Cases {\n    func testOld() {}\n}\n"
        after = "class Cases {\n    func testOld() {}\n    func testNew() {}\n}\n"
        patch = "".join(difflib.unified_diff(before.splitlines(True), after.splitlines(True), n=0))
        plan = selection.select([selection.TEST_FILE], after, before, patch)
        self.assertIn("testNew", plan["selected_tests"])
        self.assertNotIn("testOld", plan["selected_tests"])

    def test_setup_changes_select_all(self):
        before = "class Cases {\n    override func setUpWithError() { print(1) }\n    func testOne() {}\n    func testTwo() {}\n}\n"
        after = before.replace("print(1)", "print(2)")
        patch = "".join(difflib.unified_diff(before.splitlines(True), after.splitlines(True), n=0))
        plan = selection.select([selection.TEST_FILE], after, before, patch)
        self.assertEqual(plan["selected_tests"], ["testOne", "testTwo"])

    def test_force_all_remains_available(self):
        plan = selection.select([], SOURCE, force_all=True)
        self.assertEqual(len(plan["selected_tests"]), plan["available_count"])
        self.assertTrue(plan["run_all_ui"])

    def test_new_test_class_runs_the_whole_ui_bundle(self):
        plan = selection.select(["ios/iap2locUITests/NewFeatureTests.swift"], SOURCE)
        self.assertTrue(plan["run_all_ui"])

    def test_unrecognised_test_source_cannot_silently_skip_ui_tests(self):
        with self.assertRaises(ValueError):
            selection.select([], "class Empty {}")

    def test_screenshot_check_requires_selected_evidence_only(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            plan = {"screenshot_tests": ["testOne"]}
            (path / "one.png").write_bytes(b"test attachment")
            (path / "manifest.json").write_text(json.dumps([{
                "testIdentifier": "InterfaceTests/testOne()", "attachments": [{"exportedFileName": "one.png"}]
            }]))
            selection.verify(plan, path)
            with self.assertRaises(SystemExit):
                selection.verify({"screenshot_tests": ["testMissing"]}, path)

    def test_unit_only_run_does_not_require_screenshots(self):
        selection.verify({"screenshot_tests": []}, Path("no-ui-results"))

    def test_baseline_must_be_a_successful_ancestor(self):
        response = mock.MagicMock()
        response.__enter__.return_value = io.StringIO(json.dumps({"workflow_runs": [
            {"head_sha": "other-history"}, {"head_sha": "verified-ancestor"}
        ]}))
        with mock.patch.dict(os.environ, {"GITHUB_REPOSITORY": "owner/repo", "GITHUB_HEAD_REF": "feat/ui"}), \
                mock.patch.object(selection.urllib.request, "urlopen", return_value=response), \
                mock.patch.object(selection.subprocess, "run", side_effect=[
                    SimpleNamespace(returncode=1), SimpleNamespace(returncode=0)]):
            self.assertEqual(selection.last_successful("current"), "verified-ancestor")

    def test_api_failure_does_not_invent_a_verified_baseline(self):
        with mock.patch.dict(os.environ, {"GITHUB_REPOSITORY": "owner/repo", "GITHUB_HEAD_REF": "feat/ui"}), \
                mock.patch.object(selection.urllib.request, "urlopen", side_effect=TimeoutError):
            self.assertIsNone(selection.last_successful("current"))


if __name__ == "__main__":
    unittest.main()
