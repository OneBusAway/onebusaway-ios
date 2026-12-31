#!/usr/bin/env python3
"""Unit tests for scripts/verify_spm_consumer."""

import subprocess
import sys
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parent.parent
_script_path = REPO_ROOT / "scripts" / "verify_spm_consumer"
verifier = SourceFileLoader("verify_spm_consumer", str(_script_path)).load_module()


class VerifySPMConsumerTests(unittest.TestCase):
    def test_self_test_flag_succeeds(self):
        res = subprocess.run(
            [sys.executable, str(_script_path), "--self-test"],
            capture_output=True,
            text=True,
            encoding="utf-8",
        )
        self.assertEqual(res.returncode, 0, res.stderr)

    def test_generated_package_references_all_three_products(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            verifier.write_consumer_package(tmp, REPO_ROOT)
            manifest = (tmp / "Package.swift").read_text(encoding="utf-8")
            self.assertIn('.product(name: "OBAKitCore"', manifest)
            self.assertIn('.product(name: "OBAKit"', manifest)
            self.assertIn('.product(name: "OBAKitWatch"', manifest)
            self.assertIn('.swiftLanguageMode(.v6)', manifest)
            self.assertFalse((tmp / "Package.resolved").exists())

    def test_build_command_enables_cas_and_omits_resolved_pinning(self):
        cmd = verifier.build_command("ConsumeriOS", "generic/platform=iOS", "DerivedData-Consumer", "/tmp/spm", "/tmp/cas")
        self.assertIn("COMPILATION_CACHE_ENABLE_CACHING=YES", cmd)
        self.assertTrue(any(arg.startswith("COMPILATION_CACHE_CAS_PATH=") for arg in cmd))
        self.assertNotIn("-onlyUsePackageVersionsFromResolvedFile", cmd)

    def test_write_consumer_package_uses_custom_repo_name_and_posix_path(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            fake_repo = root / "custom-oba-fork"
            fake_repo.mkdir()
            consumer_dir = root / "consumer"
            consumer_dir.mkdir()
            verifier.write_consumer_package(consumer_dir, fake_repo)
            manifest = (consumer_dir / "Package.swift").read_text(encoding="utf-8")
            ios_src = (consumer_dir / "Sources" / "ConsumeriOS" / "ConsumeriOS.swift").read_text(encoding="utf-8")
            watch_src = (consumer_dir / "Sources" / "ConsumerWatchOS" / "ConsumerWatchOS.swift").read_text(encoding="utf-8")
        self.assertIn(f'.package(path: "{fake_repo.as_posix()}")', manifest)
        self.assertEqual(manifest.count('package: "custom-oba-fork"'), 4)
        self.assertIn("import OBAKitCore", ios_src)
        self.assertIn("import OBAKit", ios_src)
        self.assertIn("import OBAKitCore", watch_src)
        self.assertIn("import OBAKitWatch", watch_src)

    def test_build_command_omits_optional_flags_when_unset(self):
        cmd = verifier.build_command("ConsumerWatchOS", "generic/platform=watchOS", None, None, None)
        self.assertEqual(
            cmd,
            [
                "xcodebuild",
                "build",
                "-scheme",
                "ConsumerWatchOS",
                "-destination",
                "generic/platform=watchOS",
                "CODE_SIGNING_ALLOWED=NO",
                "-quiet",
            ],
        )

    def test_build_command_resolves_optional_paths(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            base = Path(tmpdir)
            dd = base / "dd"
            spm = base / "spm"
            cas = base / "cas"
            cmd = verifier.build_command("ConsumeriOS", "generic/platform=iOS", str(dd), str(spm), str(cas))
        self.assertIn("-derivedDataPath", cmd)
        self.assertEqual(cmd[cmd.index("-derivedDataPath") + 1], str(dd.resolve()))
        self.assertIn("-clonedSourcePackagesDirPath", cmd)
        self.assertEqual(cmd[cmd.index("-clonedSourcePackagesDirPath") + 1], str(spm.resolve()))
        self.assertIn(f"COMPILATION_CACHE_CAS_PATH={cas.resolve()}", cmd)

    def test_main_dispatches_expected_schemes_for_platform_flag(self):
        cases = [
            (["verify_spm_consumer", "--platform", "ios"], [("ConsumeriOS", "generic/platform=iOS")]),
            (["verify_spm_consumer", "--platform", "watchos"], [("ConsumerWatchOS", "generic/platform=watchOS")]),
            (
                ["verify_spm_consumer"],
                [
                    ("ConsumeriOS", "generic/platform=iOS"),
                    ("ConsumerWatchOS", "generic/platform=watchOS"),
                ],
            ),
        ]
        for argv, expected in cases:
            with self.subTest(argv=argv):
                with (
                    mock.patch.object(sys, "argv", argv),
                    mock.patch.object(verifier, "run_build") as mock_build,
                ):
                    verifier.main()
                actual = [(call.args[1], call.args[2]) for call in mock_build.call_args_list]
                self.assertEqual(actual, expected)


if __name__ == "__main__":
    unittest.main()
