"""Tests for embed-sparkle.sh (POSIX sh, runs on Linux & macOS),
fetch-sparkle.sh, and build-direct.sh (zsh + plutil)."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parents[1]


class EmbedSparkleTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.log = self.root / "codesign.jsonl"

        ditto = self.bin / "ditto"
        ditto.write_text("#!/bin/sh\nset -e\ncp -R \"$1\" \"$2\"\n")
        ditto.chmod(0o755)

        codesign = self.bin / "codesign"
        codesign.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "with open(os.environ['LOG'], 'a') as f:\n"
            "    f.write(json.dumps(sys.argv[1:]) + '\\n')\n"
        )
        codesign.chmod(0o755)

        security = self.bin / "security"
        security.write_text("#!/bin/sh\necho '  1) HASH \"Developer ID Application: Test (TEAM)\"'\n")
        security.chmod(0o755)

        fw = self.root / "src/Vendor/Sparkle/Sparkle.framework"
        ver = fw / "Versions/B"
        (ver / "XPCServices/Downloader.xpc/Contents/MacOS").mkdir(parents=True)
        (ver / "XPCServices/Downloader.xpc/Contents/MacOS/Downloader").write_text("bin")
        (ver / "XPCServices/NewHelper.xpc/Contents/MacOS").mkdir(parents=True)
        (ver / "XPCServices/NewHelper.xpc/Contents/MacOS/NewHelper").write_text("bin")
        (ver / "Updater.app/Contents/MacOS").mkdir(parents=True)
        (ver / "Updater.app/Contents/MacOS/Updater").write_text("bin")
        auto = ver / "Autoupdate"
        auto.write_text("bin")
        auto.chmod(0o755)
        main_bin = ver / "Sparkle"
        main_bin.write_text("dylib")
        main_bin.chmod(0o755)
        (fw / "Versions/Current").symlink_to("B")
        self.products = self.root / "products"
        self.products.mkdir()

    def run_embed(self, **env_overrides):
        env = dict(
            os.environ,
            PATH=f"{self.bin}:{os.environ['PATH']}",
            DIRECT_EDITION_BUILD="YES",
            SRCROOT=str(self.root / "src"),
            BUILT_PRODUCTS_DIR=str(self.products),
            FRAMEWORKS_FOLDER_PATH="Frameworks",
            CODESIGN_BIN=str(self.bin / "codesign"),
            SECURITY_BIN=str(self.bin / "security"),
            CODESIGN_RETRY_DELAY="0",
            LOG=str(self.log),
        )
        env.update(env_overrides)
        return subprocess.run(
            ["/bin/sh", str(SCRIPTS / "embed-sparkle.sh")],
            env=env, text=True, capture_output=True,
        )

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def test_noop_outside_direct_build(self):
        res = self.run_embed(DIRECT_EDITION_BUILD="NO")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertFalse((self.products / "Frameworks/Sparkle.framework").exists())

    def test_discovers_nested_helpers_and_timestamps_only_developer_id(self):
        res = self.run_embed(
            EXPANDED_CODE_SIGN_IDENTITY="Developer ID Application: Test (TEAM)",
            EXPANDED_CODE_SIGN_IDENTITY_NAME="Developer ID Application: Test (TEAM)",
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        calls = self.calls()
        targets = [Path(c[-1]).name for c in calls]
        self.assertIn("NewHelper", targets)
        self.assertIn("NewHelper.xpc", targets)
        self.assertIn("Downloader.xpc", targets)
        self.assertIn("Updater.app", targets)
        self.assertIn("Autoupdate", targets)
        self.assertEqual(targets[-1], "Sparkle.framework")
        self.assertTrue(all("--timestamp" in c for c in calls))

    def test_apple_development_skips_timestamp_for_offline_builds(self):
        res = self.run_embed(
            EXPANDED_CODE_SIGN_IDENTITY="DEADBEF",
            EXPANDED_CODE_SIGN_IDENTITY_NAME="Apple Development: Test (TEAM)",
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        calls = self.calls()
        self.assertTrue(len(calls) >= 5)
        self.assertTrue(all("--timestamp" not in c for c in calls))


@unittest.skipUnless(shutil.which("zsh"), "requires zsh")
class FetchSparkleTests(unittest.TestCase):
    def test_incomplete_vendor_dir_triggers_redownload_and_uses_https_redirect_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "Scripts").mkdir()
            shutil.copy2(SCRIPTS / "fetch-sparkle.sh", root / "Scripts/fetch-sparkle.sh")
            vendor = root / "Vendor/Sparkle"
            vendor.mkdir(parents=True)
            (vendor / ".version").write_text("2.11.0\n")
            bin_dir = root / "bin"
            bin_dir.mkdir()
            log = root / "curl.log"
            curl = bin_dir / "curl"
            curl.write_text(
                "#!/bin/sh\necho \"$*\" > \"$CURL_LOG\"\n"
                "while [ $# -gt 0 ]; do if [ \"$1\" = -o ]; then echo bad > \"$2\"; fi; shift; done\n"
            )
            curl.chmod(0o755)
            shasum = bin_dir / "shasum"
            shasum.write_text("#!/bin/sh\necho 0000  \"$3\"\n")
            shasum.chmod(0o755)
            res = subprocess.run(
                ["zsh", str(root / "Scripts/fetch-sparkle.sh")],
                env=dict(os.environ, PATH=f"{bin_dir}:{os.environ['PATH']}",
                         CURL_LOG=str(log), SHASUM_BIN=str(shasum)),
                text=True, capture_output=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("checksum mismatch", res.stderr)
            flags = log.read_text()
            self.assertIn("--proto-redir =https", flags)
            self.assertIn("--connect-timeout", flags)
            self.assertIn("--retry", flags)
            self.assertEqual(list((root / "Vendor").glob("Sparkle.tmp.*")), [])


@unittest.skipUnless(shutil.which("zsh") and shutil.which("plutil"), "requires macOS tools")
class BuildDirectTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / "Scripts").mkdir()
        shutil.copy2(SCRIPTS / "build-direct.sh", self.root / "Scripts/build-direct.sh")
        (self.root / "Vendor/Sparkle/Sparkle.framework").mkdir(parents=True)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        shim = self.bin / "shim"
        shim.write_text(
            "#!/usr/bin/env python3\n"
            "import os, plistlib, sys\n"
            "from pathlib import Path\n"
            "tool, args = Path(sys.argv[0]).name, sys.argv[1:]\n"
            "if tool == 'xcodebuild':\n"
            "    if '-version' in args: print('Xcode')\n"
            "    elif '-showBuildSettings' in args:\n"
            "        assert '-target' in args and '-scheme' not in args\n"
            "        print('    MARKETING_VERSION = 1.6.0\\n    CURRENT_PROJECT_VERSION = 18')\n"
            "    elif 'build' in args:\n"
            "        dd = Path(args[args.index('-derivedDataPath') + 1])\n"
            "        c = dd / 'Build/Products/Release/System Headroom Direct.app/Contents'\n"
            "        (c / 'MacOS').mkdir(parents=True)\n"
            "        (c / 'MacOS/System Headroom Direct').write_text('bin')\n"
            "        (c / 'Frameworks/Sparkle.framework').mkdir(parents=True)\n"
            "        (c / 'Info.plist').write_bytes(plistlib.dumps({\n"
            "            'CFBundleShortVersionString': '1.6.0', 'CFBundleVersion': '18',\n"
            "            'CFBundleIdentifier': 'com.vinnycarpenter.SystemHeadroom.Direct',\n"
            "            'CFBundleExecutable': 'System Headroom Direct',\n"
            "            'SUFeedURL': 'https://www.macheadroom.com/direct/appcast.xml',\n"
            "            'SUPublicEDKey': 'key',\n"
            "        }))\n"
            "elif tool == 'codesign':\n"
            "    sys.stdout.buffer.write(plistlib.dumps({}))\n"
            "elif tool == 'launchctl':\n"
            "    assert args == ['managername']\n"
            "    print(os.environ['LAUNCHD_SESSION'])\n"
        )
        shim.chmod(0o755)
        for t in ("xcodebuild", "codesign", "lipo", "launchctl"):
            (self.bin / t).symlink_to(shim)

    def run_build(self, *args, session):
        return subprocess.run(
            ["zsh", str(self.root / "Scripts/build-direct.sh"), *args],
            env=dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}",
                     LAUNCHD_SESSION=session),
            text=True, capture_output=True,
        )

    def build_ran(self):
        return (self.root / "build/direct").exists()

    def test_build_direct_ad_hoc_scopes_show_build_settings_to_target(self):
        res = self.run_build("--ad-hoc", session="Aqua")
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)

    def assert_stops_before_building(self, session):
        res = self.run_build(session=session)
        self.assertEqual(res.returncode, 1, res.stdout + res.stderr)
        self.assertIn(session, res.stderr)
        self.assertIn("--ad-hoc", res.stderr)
        self.assertFalse(self.build_ran())

    def test_build_direct_stops_before_building_in_a_daemon_hosted_shell(self):
        self.assert_stops_before_building("System")

    def test_build_direct_stops_before_building_over_ssh(self):
        self.assert_stops_before_building("Background")

    def test_build_direct_ad_hoc_builds_without_a_desktop_session(self):
        res = self.run_build("--ad-hoc", session="System")
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertTrue(self.build_ran())

    def test_build_direct_development_signing_builds_in_a_desktop_session(self):
        res = self.run_build(session="Aqua")
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertTrue(self.build_ran())


if __name__ == "__main__":
    unittest.main()
