#!/usr/bin/env python3
"""Prepare test-only source and target in a disposable, exact-head copy of Jimmy."""
import argparse
from pathlib import Path
import plistlib
import shutil

args = argparse.ArgumentParser()
args.add_argument("project", type=Path)
args.add_argument("port", type=int)
a = args.parse_args()
root = a.project.resolve()
assert root.is_dir() and not (root / ".git").exists(), "Use the extracted disposable source tree, not a git checkout"
if not 1 <= a.port <= 65535:
    raise SystemExit("Invalid local fixture port")
here = Path(__file__).resolve().parent

def patch(path, old, new):
    path = root / path
    text = path.read_text()
    assert text.count(old) == 1, (path, old, text.count(old))
    path.write_text(text.replace(old, new, 1))

shutil.copyfile(here / "FixtureSeed.swift", root / "Packages/JimmyKit/Sources/JimmyKit/Store/CK248FixtureSeed.swift")
shutil.copyfile(here / "FixtureApp.swift", root / "Jimmy/CK248Proof.swift")
tests = root / "TestsGeneratedCK248"
tests.mkdir()
template = (here / "CK248ProofUITests.swift").read_text()
assert template.count("@CK248_PORT@") == 1
(tests / "CK248ProofUITests.swift").write_text(template.replace("@CK248_PORT@", str(a.port)))
patch("Jimmy/JimmyApp.swift",
      'private let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil',
      'private let isRunningUnitTests = CK248Proof.enabled || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil')
patch("Jimmy/JimmyApp.swift",
      'let databasePath = AppModel.launchDatabasePath(isRunningUnitTests: isRunningUnitTests)',
      'let databasePath = CK248Proof.enabled ? CK248Proof.prepareModelPath() : AppModel.launchDatabasePath(isRunningUnitTests: isRunningUnitTests)')
patch("Jimmy/JimmyApp.swift",
      '        .environment(ShellStore.shared)',
      '        .safeAreaInset(edge: .top) { if CK248Proof.enabled { CK248ProofControls() } }\n        .environment(ShellStore.shared)')
patch("project.yml", "\nschemes:\n", """
  CK248ProofUITests:
    type: bundle.ui-testing
    platform: iOS
    sources: [TestsGeneratedCK248]
    dependencies:
      - target: Jimmy
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: $(JIMMY_BUNDLE_ID_PREFIX).Jimmy.CK248ProofUITests
        GENERATE_INFOPLIST_FILE: YES
        TEST_TARGET_NAME: Jimmy
        SWIFT_DEFAULT_ACTOR_ISOLATION: nonisolated
schemes:
  CK248Proof:
    build:
      targets:
        Jimmy: all
        CK248ProofUITests: [test]
    test:
      targets:
        - CK248ProofUITests
""")
# Loopback fixture only; there is no ATS or project change in the product commit.
plist_path = root / "Jimmy/Info.plist"
info = plistlib.loads(plist_path.read_bytes())
info.setdefault("NSAppTransportSecurity", {})["NSAllowsLocalNetworking"] = True
plist_path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_XML, sort_keys=False))
