"""Exercise installation and rollback without downloads or changes to /Applications."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
APP = "Realme TWS Mac Controller.app"

# Only the installer subprocess sees these shims. Real moves are confined to its temp dir.
SHIM = r'''#!/usr/bin/env python3
import os
from pathlib import Path
import subprocess
import sys

command = Path(sys.argv[0]).name
scenario = os.environ["INSTALL_TEST_SCENARIO"]
args = sys.argv[1:]
if command == "curl":
    Path(args[-1]).write_text("fixture archive")
elif command == "ditto":
    output = Path(args[-1])
    output.mkdir()
    if scenario != "missing_bundle":
        contents = output / "Realme TWS Mac Controller.app" / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Info.plist").write_text("fixture plist")
        binary = contents / "MacOS" / "BudsBar"
        binary.write_text("replacement")
        binary.chmod(0o755)
elif command == "plutil":
    if args[0] == "-extract":
        print("BudsBar")
elif command == "codesign":
    sys.exit(1 if scenario == "invalid_signature" else 0)
elif command == "xattr":
    sys.exit(1 if scenario == "quarantine_failure" else 0)
elif command == "open":
    sys.exit(1 if scenario == "launch_failure" else 0)
elif command == "mv":
    if scenario == "replacement_failure" and args[0].endswith("/replacement.app"):
        sys.exit(1)
    if scenario == "staging_failure" and args[-1].endswith("/replacement.app"):
        sys.exit(1)
    sys.exit(subprocess.call(["/bin/mv", *args]))
'''


class InstallerTests(unittest.TestCase):
    def run_install(self, scenario, existing=True):
        with tempfile.TemporaryDirectory(prefix="budsbar-installer-test-") as tmp:
            root = Path(tmp)
            install_dir = root / "Applications"
            install_dir.mkdir()
            destination = install_dir / APP
            if existing:
                destination.mkdir()
                (destination / "old-version").write_text("original")
            bin_dir = root / "bin"
            bin_dir.mkdir()
            shim = bin_dir / "shim"
            shim.write_text(SHIM)
            shim.chmod(0o755)
            for command in ("curl", "ditto", "plutil", "codesign", "xattr", "open", "mv"):
                (bin_dir / command).symlink_to(shim)
            env = dict(os.environ, PATH=f"{bin_dir}:{os.environ['PATH']}",
                       BUDSBAR_INSTALL_DIR=str(install_dir), INSTALL_TEST_SCENARIO=scenario,
                       TMPDIR=tmp)
            result = subprocess.run(["/bin/sh", str(ROOT / "install.sh")], env=env,
                                    capture_output=True, text=True, errors="replace", timeout=15)
            if scenario == "success":
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual((destination / "Contents/MacOS/BudsBar").read_text(), "replacement")
                self.assertFalse((destination / "old-version").exists())
            else:
                self.assertNotEqual(result.returncode, 0)
                if existing:
                    self.assertEqual((destination / "old-version").read_text(), "original")
                    self.assertFalse((destination / "Contents").exists())
                else:
                    self.assertFalse(destination.exists())
            self.assertEqual(list(install_dir.glob(".budsbar-install.*")), [])

    def test_fresh_install(self):
        self.run_install("success", existing=False)

    def test_upgrade(self):
        self.run_install("success")

    def test_failures_preserve_existing_app(self):
        for scenario in ("missing_bundle", "invalid_signature", "quarantine_failure",
                         "staging_failure", "replacement_failure", "launch_failure"):
            with self.subTest(scenario=scenario):
                self.run_install(scenario)

    def test_failed_fresh_install_cleans_up(self):
        self.run_install("launch_failure", existing=False)


if __name__ == "__main__":
    unittest.main()
