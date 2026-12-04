#!/usr/bin/env python3
"""Select affected UI tests since the last successful run; unit tests remain full."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import urllib.error
import urllib.parse
import urllib.request

ROOT = Path(__file__).resolve().parents[2]
TEST_FILE = "ios/iap2locUITests/InterfaceTests.swift"
QUICK = {"testQuickParametersStayInSyncWithFullForm", "testAutomaticAccuracyAndManualAltitudeStayInSync", "testFullFormRandomRangesRemainAvailable",
         "testQuickRadiusSliderStaysInSync"}
CONSOLE = {"testConsoleSelectionPathAndSearch", "testContinuousPanelDrag",
           "testAccessibilityTextAndLandscape", "testPointHalfPanelFollowsOffsetAndExpandsFromContent",
           "testModeAndPathSegmentsSupportPressAndSlide"}
MAP = {"testOffsetRangeAtDifferentZoomLevels", "testConsoleSelectionPathAndSearch",
       "testSingleLocationTapKeepsTheSelectedCoordinate", "testUnavailableEndpointFeedback",
       "testAccessibilityTextAndLandscape"}
PATH = {"testPathControlsAndClear", "testConsoleSelectionPathAndSearch",
        "testDrawingFavoritesAndModeRoundTrip", "testUnselectedParametersAndSpeedRanges"}
NEW_POINT = {"testFreshLaunchAndMapStyles", "testPointSelectionAfterOffsetEdits",
             "testFirstOnboardingCompletionAllowsImmediateMapPicking"}
TRANSFER = {"testConfigurationTransferEntries"}
GUIDE = {"testOnboardingLight", "testOnboardingDark", "testAAAOnboardingBlocksConsentAndCloseUntilDisclaimerRead"}
DISCLAIMER = {"testDisclaimerLinksOpenTheBundledDocument"}
DEPENDENCIES = {
    "UI/DesignSystem.swift": MAP | CONSOLE | QUICK | PATH | NEW_POINT,
    "App/AppSettings.swift": GUIDE | DISCLAIMER,
    "App/IdentityStore.swift": GUIDE | {"testLogsAndSettings", "testUnavailableEndpointFeedback"},
    "Core/IdentitySource.swift": GUIDE | {"testLogsAndSettings", "testUnavailableEndpointFeedback"},
    "Core/ProvisionedIdentity.swift": GUIDE | {"testLogsAndSettings", "testUnavailableEndpointFeedback"},
    "UI/ControlPanel.swift": QUICK | CONSOLE | PATH | NEW_POINT,
    "UI/LocationQuickControls.swift": QUICK | CONSOLE | PATH | NEW_POINT,
    "UI/ConsoleView.swift": MAP | CONSOLE | QUICK | PATH | NEW_POINT,
    "UI/PathQuickControls.swift": PATH,
    "UI/MapTools.swift": MAP | CONSOLE | QUICK | PATH | NEW_POINT,
    "UI/PlaceSearchSheet.swift": MAP | PATH,
    "UI/ConfigTransferView.swift": TRANSFER,
    "UI/RouteSheet.swift": PATH,
    "Core/AppConfig.swift": TRANSFER | {"testDrawingFavoritesAndModeRoundTrip"},
    "App/AppModel.swift": MAP | CONSOLE | QUICK | PATH | NEW_POINT | TRANSFER,
    "UI/ConnectionSheet.swift": {"testUnavailableEndpointFeedback"},
    "UI/MapPicker.swift": MAP | PATH | NEW_POINT,
    "UI/TargetConfigSheet.swift": QUICK | {"testParameterValidationAndCancel", "testOffsetRangeAtDifferentZoomLevels"},
    "UI/OnboardingView.swift": GUIDE | DISCLAIMER,
    "UI/SettingsView.swift": TRANSFER | DISCLAIMER | {"testAccessibilityTextAndLandscape"},
    "UI/DisclaimerView.swift": DISCLAIMER | GUIDE | {"testFirstOnboardingCompletionAllowsImmediateMapPicking"},
    "Resources/disclaimer.md": DISCLAIMER | GUIDE | {"testFirstOnboardingCompletionAllowsImmediateMapPicking"},
    "UI/LogView.swift": {"testLogsAndSettings", "testAppearancePersistence"},
    "App/MapDatum.swift": MAP,
    "App/ReportedLocation.swift": MAP | GUIDE,
    "App/LocationReporter.swift": MAP | GUIDE,
    "Core/LocationTarget.swift": QUICK | MAP | PATH,
    "Core/RoutePath.swift": PATH,
}


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True, encoding="utf-8", stderr=subprocess.PIPE)


def methods(source):
    """Class-level methods only; nested local helpers belong to their parent method."""
    matches = list(re.finditer(r"^    (?:(?:private|override) )?func (\w+)\(", source, re.M))
    result = {}
    for index, match in enumerate(matches):
        end = matches[index + 1].start() if index + 1 < len(matches) else len(source)
        result[match[1]] = (source.count("\n", 0, match.start()) + 1,
                            source.count("\n", 0, end) + 1, source[match.start():end])
    return result


def callers(functions, changed):
    affected = set(changed)
    while True:
        expanded = affected | {name for name, (_, _, body) in functions.items()
                               if any(re.search(r"\b" + re.escape(callee) + r"\s*\(", body)
                                      for callee in affected)}
        if expanded == affected:
            return affected
        affected = expanded


def changed_methods(patch, before, after):
    changed = set()
    for old, old_count, new, new_count in re.findall(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@", patch, re.M):
        for start, count, functions in [(int(old), int(old_count or 1), before),
                                        (int(new), int(new_count or 1), after)]:
            if count == 0:
                continue
            end = start + count
            changed |= {name for name, (first, last, _) in functions.items() if start < last and end > first}
    return changed


def select(paths, current, previous="", patch="", force_all=False, project_patch=""):
    functions = methods(current)
    available = {name for name in functions if name.startswith("test")}
    if not available:
        raise ValueError("No UI test methods found; refusing to silently skip UI validation.")
    selected = set(available) if force_all else set()
    reasons = []
    for path in paths:
        if path == TEST_FILE:
            changed = changed_methods(patch, methods(previous), functions)
            # setUp is invoked by XCTest rather than an explicit call in the source.
            affected = available if not changed or "setUpWithError" in changed else callers(functions, changed) & available
            selected |= affected
            reasons.append(f"{path}: changed tests and callers of changed helpers")
        elif path.startswith("ios/iap2loc/"):
            relative = path.removeprefix("ios/iap2loc/")
            if relative in DEPENDENCIES:
                selected |= DEPENDENCIES[relative] & available
            elif relative.startswith(("UI/", "App/", "Assets.xcassets/")) or relative == "Info.plist":
                # Shared/new UI and application wiring can affect every screen.
                selected |= available
            reasons.append(path)
        elif path == "ios/project.yml" and bundled_resource_change_only(project_patch):
            selected |= DISCLAIMER & available
            reasons.append("ios/project.yml: bundle the local disclaimer resource only")
        elif path.startswith("ios/Shared/") or path in {"ios/project.yml", "ios/iap2loc/Info.plist"}:
            selected |= available
            reasons.append(path)
        elif path.startswith("ios/iap2locUITests/"):
            selected |= available
            reasons.append(path)
    evidence = sorted(selected & callers(functions, {"capture"}))
    # All current visual cases call capture directly or through an onboarding helper.
    return {"selected_tests": sorted(selected), "screenshot_tests": evidence, "reasons": reasons,
            "available_count": len(available), "run_all_ui": selected == available}


def bundled_resource_change_only(patch):
    changes = [line for line in patch.splitlines()
               if line.startswith(("+", "-")) and not line.startswith(("+++", "---"))]
    allowed = {'- "Resources"', '- path: iap2loc/Resources', 'buildPhase: resources'}
    return bool(changes) and all(line.startswith("+") and line[1:].strip() in allowed for line in changes)


def focused_plan(plan, source, names):
    requested = {name.strip() for name in names.split(",") if name.strip()}
    available = {name for name in methods(source) if name.startswith("test")}
    if not requested or requested - available:
        raise ValueError("Focused UI selection contains empty or unknown test names")
    plan["selected_tests"] = sorted(requested)
    plan["screenshot_tests"] = sorted(requested & callers(methods(source), {"capture"}))
    plan["run_all_ui"] = requested == available
    plan["scope"] = "selected"
    plan["reasons"].append("Explicit focused diagnosis; not an incremental verification baseline")
    return plan


def last_successful(head):
    repository = os.environ.get("GITHUB_REPOSITORY")
    branch = os.environ.get("GITHUB_HEAD_REF") or os.environ.get("GITHUB_REF_NAME")
    if not repository or not branch:
        return None
    query = urllib.parse.urlencode({"branch": branch, "status": "success", "per_page": 30})
    url = f"https://api.github.com/repos/{repository}/actions/workflows/ios.yml/runs?{query}"
    headers = {"Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"}
    if os.environ.get("GH_TOKEN"):
        headers["Authorization"] = "Bearer " + os.environ["GH_TOKEN"]
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=20) as response:
            runs = json.load(response)["workflow_runs"]
        for run in runs:
            if run.get("display_title", "").startswith("UI diagnostic:"):
                continue
            candidate = run["head_sha"]
            if subprocess.run(["git", "merge-base", "--is-ancestor", candidate, head], cwd=ROOT,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
                return candidate
    except (OSError, urllib.error.URLError, KeyError, ValueError):
        pass
    return None


def verify(plan, directory):
    expected = set(plan["screenshot_tests"])
    if not expected:
        print("No selected screenshot-producing UI cases; unit-test results are still exported.")
        return
    manifest = json.loads((directory / "manifest.json").read_text())
    captured = set()
    for entry in manifest:
        name = entry["testIdentifier"].split("/")[-1].removesuffix("()")
        if any(item.get("exportedFileName", "").endswith(".png") and
               (directory / item["exportedFileName"]).is_file() for item in entry.get("attachments", [])):
            captured.add(name)
    missing = expected - captured
    if missing:
        raise SystemExit("Missing screenshot evidence for selected tests: " + ", ".join(sorted(missing)))
    print(f"Verified screenshots for {len(expected)} selected UI tests.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base")
    parser.add_argument("--head", default="HEAD")
    parser.add_argument("--scope", choices=["changed", "all"], default="changed")
    parser.add_argument("--only", default="")
    parser.add_argument("--output")
    parser.add_argument("--verify", type=Path)
    parser.add_argument("--plan", type=Path)
    args = parser.parse_args()
    if args.verify:
        verify(json.loads(args.plan.read_text()), args.verify)
        return
    head = git("rev-parse", args.head).strip()
    base = args.base or last_successful(head)
    current = git("show", f"{head}:{TEST_FILE}")
    paths, previous, patch, project_patch = [], "", "", ""
    if base:
        paths = list(filter(None, git("diff", "--name-only", "-z", base, head).split("\0")))
        try:
            previous = git("show", f"{base}:{TEST_FILE}")
        except subprocess.CalledProcessError:
            previous = ""
        patch = git("diff", "--unified=0", base, head, "--", TEST_FILE)
        project_patch = git("diff", "--unified=0", base, head, "--", "ios/project.yml")
    full = args.scope == "all" or not base
    plan = select(paths, current, previous, patch, force_all=full, project_patch=project_patch)
    plan.update(base=base, head=head, scope="all" if full else "changed", changed_paths=paths)
    if args.only.strip():
        plan = focused_plan(plan, current, args.only)
    if not base:
        plan["reasons"].append("No successful ancestor available; initial verification includes all UI cases.")
    encoded = json.dumps(plan, ensure_ascii=False, separators=(",", ":"))
    print(json.dumps(plan, ensure_ascii=False, indent=2))
    if args.output:
        with open(args.output, "a", encoding="utf-8") as output:
            output.write("ui_plan=" + encoded + "\n")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
            summary.write(f"### UI test scope: {plan['scope']}\n\nBase: `{base or 'initial run'}`\n\n")
            summary.write(f"Selected **{len(plan['selected_tests'])}/{plan['available_count']}** UI cases. Unit tests remain full.\n\n")
            summary.writelines(f"- `{name}`\n" for name in plan["selected_tests"])


if __name__ == "__main__":
    main()
