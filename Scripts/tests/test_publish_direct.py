"""Exercise publication staging and receipts without Keychain or network access.

Run: python3 -m unittest discover -s Scripts/tests -p 'test_publish_direct.py'
The real script and manifest generator run against fake signing, disk-image,
Sparkle, AWS, and HTTP commands. Only local temporary files are used.
"""

from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parents[1]
FAKE_TOOL = r'''#!/usr/bin/env python3
import json
import os
from pathlib import Path
import plistlib
import shutil
import sys
from urllib.parse import urlsplit

tool = Path(sys.argv[0]).name
args = sys.argv[1:]
with open(os.environ["COMMAND_LOG"], "a") as log:
    log.write(json.dumps([tool] + args) + "\n")
cloud = Path(os.environ["FAKE_CLOUD"])
if tool == "codesign":
    if "--entitlements" in args:
        assert "--xml" in args
        sys.stdout.buffer.write(plistlib.dumps({}))
    elif "-dv" in args:
        print("Authority=" + os.environ.get("CODESIGN_AUTHORITY", "Developer ID Application: Example Developer (TEAM123456)"))
        team = os.environ.get("CODESIGN_TEAM", "TEAM123456")
        if team:
            print("TeamIdentifier=" + team)
        flags = os.environ.get("CODESIGN_FLAGS", "CodeDirectory flags=0x10000(runtime)")
        if flags:
            print(flags)
        ts = os.environ.get("CODESIGN_TIMESTAMP", "Timestamp=test")
        if ts:
            print(ts)
elif tool in ("xcrun", "spctl", "lipo"):
    pass
elif tool == "hdiutil":
    if args[0] == "attach":
        mount = Path(args[args.index("-mountpoint") + 1])
        contents = mount / "System Headroom Direct.app/Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "MacOS/System Headroom Direct").write_text("binary fixture")
        (contents / "Frameworks/Sparkle.framework").mkdir(parents=True)
        info = dict(CFBundleShortVersionString="1.1", CFBundleVersion="15",
                    CFBundleIdentifier="com.vinnycarpenter.SystemHeadroom.Direct",
                    CFBundleExecutable="System Headroom Direct", LSMinimumSystemVersion="14.0",
                    SUFeedURL="https://www.macheadroom.com/direct/appcast.xml",
                    SUEnableAutomaticChecks=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        (mount / "Applications").symlink_to("/Applications")
elif tool == "generate_appcast":
    Path(args[args.index("-o") + 1]).write_text("<rss>signed appcast fixture</rss>\n")
elif tool == "aws":
    if args[:2] == ["s3api", "head-object"]:
        bucket = args[args.index("--bucket") + 1]
        key = args[args.index("--key") + 1]
        if os.environ.get("FAIL_HEAD") == "403":
            sys.stderr.write("An error occurred (403) when calling the HeadObject operation: Forbidden\n")
            sys.exit(254)
        if not (cloud / bucket / key).is_file():
            sys.stderr.write("An error occurred (404) when calling the HeadObject operation: Not Found\n")
            sys.exit(254)
    elif args[:2] == ["s3", "rm"]:
        target = cloud / args[2][len("s3://"):]
        if target.exists():
            target.unlink()
    elif args[:2] == ["s3", "cp"]:
        def local_path(value):
            if value.startswith("s3://"):
                return cloud / value[len("s3://"):]
            return Path(value)
        source, target = map(local_path, args[2:4])
        if args[3].startswith("s3://"):
            if os.environ.get("FAIL_UPLOAD") == "1":
                sys.exit("simulated upload failure")
            fail_key = os.environ.get("FAIL_UPLOAD_KEY", "")
            if fail_key and args[3].endswith("/" + fail_key):
                sys.exit("simulated upload failure for " + fail_key)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
    elif args[:2] == ["cloudfront", "create-invalidation"]:
        print("I-TEST-INVALIDATION")
    elif args[:3] == ["cloudfront", "wait", "invalidation-completed"]:
        if os.environ.get("FAIL_INVALIDATION") == "1":
            sys.exit("simulated invalidation wait failure")
    else:
        sys.exit("Unexpected AWS arguments: " + repr(args))
elif tool == "curl":
    url = next(arg for arg in args if arg.startswith("https://"))
    remote = urlsplit(url).path.removeprefix("/direct/")
    if remote == "appcast.xml":
        source = cloud / "site/direct/appcast.xml"
    else:
        source = cloud / "release" / remote
    target = Path(args[args.index("-o") + 1])
    if os.environ.get("FAIL_VERIFY") == remote:
        target.write_text("stale public bytes")
    else:
        shutil.copyfile(source, target)
else:
    sys.exit("Unexpected fake tool " + tool)
'''


@unittest.skipUnless(shutil.which("zsh") and shutil.which("plutil"), "requires macOS tools")
class DirectPublishTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        (self.root / "Scripts").mkdir()
        for name in ("publish-direct.sh", "direct-release-metadata.py"):
            shutil.copy2(SCRIPTS / name, self.root / "Scripts" / name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        shim = self.bin / "fake-tool"
        shim.write_text(FAKE_TOOL)
        shim.chmod(0o755)
        for tool in ("codesign", "xcrun", "hdiutil", "spctl", "lipo", "aws", "curl"):
            (self.bin / tool).symlink_to(shim)
        sparkle = self.root / "Vendor/Sparkle/bin"
        sparkle.mkdir(parents=True)
        (sparkle / "generate_appcast").symlink_to(shim)
        self.dmg = self.root / "input.dmg"
        self.dmg.write_bytes(b"notarized universal DMG fixture")
        self.output = self.root / "release/staged"
        self.log = self.root / "commands.jsonl"
        self.environment = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}",
                                COMMAND_LOG=str(self.log), FAKE_CLOUD=str(self.root / "cloud"),
                                DIRECT_RELEASE_BUCKET="release", DIRECT_SITE_BUCKET="site",
                                DIRECT_CLOUDFRONT_DISTRIBUTION_ID="distribution",
                                DIRECT_DEVELOPER_TEAM_ID="")

    def run_script(self, *arguments, cwd=None, dmg=None, **environment):
        return subprocess.run(["zsh", str(self.root / "Scripts/publish-direct.sh"),
                               *arguments, str(self.dmg if dmg is None else dmg)],
                              cwd=cwd, env=dict(self.environment, **environment), text=True, capture_output=True)

    def commands(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def test_stage_only_uses_requested_directory_without_publishing(self):
        result = self.run_script("--output-dir", str(self.output), "--stage-only")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.output / "updates/latest.json").is_file())
        self.assertTrue((self.output / "appcast.xml").is_file())
        self.assertFalse((self.output / "publish.json").exists())
        self.assertFalse(any(command[0] in ("aws", "curl") for command in self.commands()))

    def test_default_staging_is_fresh_on_each_run(self):
        for _ in range(2):
            result = self.run_script()
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        directories = list((self.root / "build/direct-publish").iterdir())
        self.assertEqual(len(directories), 2)
        self.assertTrue(all(not (directory / "publish.json").exists() for directory in directories))

    def test_existing_output_directory_is_rejected_before_external_commands(self):
        self.output.mkdir(parents=True)
        receipt = self.output / "publish.json"
        receipt.write_text("prior receipt")
        result = self.run_script("--publish", "--output-dir", str(self.output))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("output directory already exists", result.stderr)
        self.assertEqual(receipt.read_text(), "prior receipt")
        self.assertEqual(self.commands(), [])

    def test_dangling_output_symlink_is_rejected(self):
        self.output.parent.mkdir(parents=True)
        self.output.symlink_to(self.root / "missing")
        result = self.run_script("--output-dir", str(self.output))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("output directory already exists", result.stderr)
        self.assertEqual(self.commands(), [])

    def test_conflicting_modes_are_rejected(self):
        result = self.run_script("--stage-only", "--publish")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("choose only one", result.stderr)
        self.assertEqual(self.commands(), [])

    def test_verified_publication_writes_receipt_after_all_http_checks(self):
        result = self.run_script("--publish", "--output-dir", str(self.output))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        receipt = json.loads((self.output / "publish.json").read_text())
        self.assertEqual(receipt["version"], "1.1")
        self.assertEqual(receipt["build"], "15")
        self.assertEqual(receipt["downloadURL"],
                         "https://www.macheadroom.com/direct/updates/System-Headroom-Direct.dmg")
        self.assertEqual(receipt["artifactURL"],
                         "https://www.macheadroom.com/direct/updates/System-Headroom-Direct-1.1-15.dmg")
        self.assertEqual(receipt["sha256"], hashlib.sha256(self.dmg.read_bytes()).hexdigest())
        self.assertEqual(receipt["cloudfrontInvalidationID"], "I-TEST-INVALIDATION")
        self.assertIsNotNone(datetime.fromisoformat(receipt["publishedAt"]).tzinfo)
        commands = self.commands()
        self.assertEqual(sum(command[0] == "curl" for command in commands), 4)
        self.assertTrue(any(command[:4] == ["aws", "cloudfront", "wait", "invalidation-completed"]
                            for command in commands))

    def test_failed_upload_never_writes_publication_receipt(self):
        result = self.run_script("--publish", "--output-dir", str(self.output), FAIL_UPLOAD="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("simulated upload failure", result.stderr)
        self.assertFalse((self.output / "publish.json").exists())
        self.assertFalse(any(command[0] == "curl" for command in self.commands()))

    def test_failed_versioned_download_never_advertises_release(self):
        result = self.run_script("--publish", "--output-dir", str(self.output),
                                 FAIL_VERIFY="updates/System-Headroom-Direct-1.1-15.dmg")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("public DMG differs", result.stderr)
        self.assertFalse((self.output / "publish.json").exists())
        self.assertEqual(sum(command[:3] == ["aws", "s3", "cp"] for command in self.commands()), 1)

    def test_failed_invalidation_never_writes_publication_receipt(self):
        result = self.run_script("--publish", "--output-dir", str(self.output), FAIL_INVALIDATION="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("simulated invalidation wait failure", result.stderr)
        self.assertFalse((self.output / "publish.json").exists())

    def test_each_failed_final_public_check_prevents_receipt(self):
        for remote in ("appcast.xml", "updates/latest.json", "updates/System-Headroom-Direct.dmg"):
            with self.subTest(remote=remote):
                output = self.root / "attempts" / remote.replace("/", "-")
                result = self.run_script("--output-dir", str(output), "--publish", FAIL_VERIFY=remote)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"public {remote} differs", result.stderr)
                self.assertFalse((output / "publish.json").exists())

    def test_sibling_keys_do_not_trigger_false_existence_and_403_aborts(self):
        updates = self.root / "cloud/release/updates"
        updates.mkdir(parents=True)
        (updates / "latest.json.bak").write_text("not a manifest")
        (updates / "System-Headroom-Direct-1.1-15.dmg.sha256").write_text("digest")
        result = self.run_script("--publish", "--output-dir", str(self.output))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

        blocked = self.run_script("--publish", "--output-dir", str(self.root / "blocked"), FAIL_HEAD="403")
        self.assertNotEqual(blocked.returncode, 0)
        self.assertIn("could not check", blocked.stderr)

    def test_codesign_requires_team_timestamp_and_anchored_runtime_flag(self):
        multi = self.run_script(
            "--stage-only", "--output-dir", str(self.root / "multi"),
            DIRECT_DEVELOPER_TEAM_ID="TEAM123456",
            CODESIGN_FLAGS="CodeDirectory flags=0x10000(runtime,library-validation)")
        self.assertEqual(multi.returncode, 0, multi.stdout + multi.stderr)

        for name, extra in [
            ("missing-team", {"CODESIGN_TEAM": ""}),
            ("not-set-team", {"CODESIGN_TEAM": "not set"}),
            ("wrong-team", {"DIRECT_DEVELOPER_TEAM_ID": "OTHERTEAM1"}),
            ("missing-timestamp", {"CODESIGN_TIMESTAMP": ""}),
            ("runtime-substring", {"CODESIGN_FLAGS": "Executable=/path/to/runtime/app"}),
        ]:
            with self.subTest(name=name):
                res = self.run_script("--stage-only", "--output-dir", str(self.root / name), **extra)
                self.assertNotEqual(res.returncode, 0)

    def test_relative_paths_resolve_against_caller_cwd(self):
        caller = self.root / "caller"
        caller.mkdir()
        local_dmg = caller / "rel.dmg"
        local_dmg.write_bytes(self.dmg.read_bytes())
        result = self.run_script("--stage-only", "--output-dir", "out", cwd=str(caller), dmg="rel.dmg")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((caller / "out/updates/latest.json").is_file())

    def test_failed_mutable_upload_rolls_back_prior_mutable_objects(self):
        updates = self.root / "cloud/release/updates"
        updates.mkdir(parents=True)
        (updates / "System-Headroom-Direct.dmg").write_bytes(b"old-alias")
        (updates / "latest.json").write_text(json.dumps({
            "version": "1.0", "build": "14", "key": "updates/old.dmg", "sha256": "old"
        }))
        result = self.run_script(
            "--publish", "--output-dir", str(self.output),
            FAIL_UPLOAD_KEY="updates/latest.json")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((updates / "System-Headroom-Direct.dmg").read_bytes(), b"old-alias")
        self.assertTrue(any(c[:3] == ["aws", "cloudfront", "create-invalidation"] for c in self.commands()))

    def test_failed_mutable_upload_removes_newly_created_first_object(self):
        result = self.run_script(
            "--publish", "--output-dir", str(self.root / "fresh-fail"),
            FAIL_UPLOAD_KEY="updates/latest.json")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.root / "cloud/release/updates/System-Headroom-Direct.dmg").exists())


if __name__ == "__main__":
    unittest.main()
