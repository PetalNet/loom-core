import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import import_loom as loom


class ImportTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.store = Path(tmp.name)
        (self.store / "repo").mkdir()
        self.target = self.store / "repo" / f"{loom.PACKAGE}_2033.apk"
        self.index(2032, "a" * 64)
        self.run_info = dict(id=15, run_number=10, run_attempt=1, status="completed", path=".github/workflows/android.yml", head_branch="main",
                             head_repository={"full_name": loom.REPOSITORY}, event="push", conclusion="success", head_sha="abc")
        self.pages = [[self.run_info]]
        self.ci_pages = [[]]
        self.cert = f"Signer #1 certificate SHA-256 digest: {loom.CERT}"
        self.badging = f"package: name='{loom.PACKAGE}' versionCode='2033' versionName='0.1.33'\nnative-code: 'arm64-v8a'"
        self.downloads = []
        self.artifacts = []
        self.prior_attempts = {}
        self.output = patch.object(loom, "output", side_effect=self.simulate)
        self.output.start()
        self.addCleanup(self.output.stop)
        updates = patch.object(loom.subprocess, "run", side_effect=self.update)
        self.fdroid = updates.start()
        self.addCleanup(updates.stop)

    def index(self, code, sha):
        versions = {sha: {"manifest": {"versionCode": code}, "file": {"sha256": sha}}}
        (self.store / "repo/index-v2.json").write_text(json.dumps({"packages": {loom.PACKAGE: {"versions": versions}}}))

    def simulate(self, *args):
        if args[:2] == ("gh", "api"):
            if "/attempts/" in args[-1]:
                return json.dumps(self.prior_attempts[args[-1]])
            self.assertEqual(args[-3:-1], ("--paginate", "--slurp"))
            pages = {"repos/PetalNet/loom-core/actions/workflows/android.yml/runs?per_page=100": self.pages,
                     "repos/PetalNet/loom-core/actions/workflows/ci.yml/runs?per_page=100": self.ci_pages}[args[-1]]
            if pages is None:
                raise subprocess.CalledProcessError(1, "gh")
            return json.dumps([{"workflow_runs": page} for page in pages])
        if args[:3] == ("gh", "run", "download"):
            self.assertEqual(args[4:7], ("-R", "github.com/PetalNet/loom-core", "-n"))
            self.assertEqual(args[-2], "-D")
            self.artifacts.append(args[7])
            self.downloads.append(int(args[3]))
            (args[-1] / f"{loom.ARTIFACT}.apk").write_text(args[3])
            return ""
        if args[0] == "java":
            self.assertEqual(args[2:6], ("-jar", loom.TOOLS / "lib/apksigner.jar", "verify", "--print-certs"))
            return self.cert
        self.assertEqual(args[0].name, "aapt")
        if self.downloads and self.downloads[-1] != 15:
            n = self.downloads[-1] + 18
            return self.badging.replace("2033", str(n + 2000)).replace("0.1.33", f"0.1.{n}")
        return self.badging

    def update(self, cmd, cwd, stdin, check):
        self.assertEqual(cmd, [self.store / ".venv/bin/fdroid", "update"])
        self.assertEqual(cwd, self.store)
        self.assertTrue(check)
        index = self.store / "repo/index-v2.json"
        data = json.loads(index.read_text())
        for apk in index.parent.glob("*.apk"):
            code = int(apk.stem.rsplit("_", 1)[1])
            sha = loom.digest(apk)
            data["packages"][loom.PACKAGE]["versions"][sha] = {"manifest": {"versionCode": code}, "file": {"sha256": sha}}
        index.write_text(json.dumps(data))

    def pull(self, check=False):
        loom.import_pending(self.store, loom.TOOLS, check, first_run=10)

    def test_check_import_and_repeat(self):
        self.ci_pages = None  # Installed before ci.yml reached main.
        self.pull(check=True)
        self.assertFalse(self.target.exists())
        self.fdroid.assert_not_called()
        self.pull()
        self.pull()
        self.assertEqual(self.downloads, [15, 15])
        self.fdroid.assert_called_once()
        self.assertEqual(loom.entries(self.store / "repo/index-v2.json")[2033], loom.digest(self.target))

    def test_two_ready_ahead_of_checkpoint_across_pages(self):
        self.pull()
        self.run_info["run_attempt"] = 2  # Already published this push.
        old_spike = dict(self.run_info, id=14, run_number=9)
        second = dict(self.run_info, id=16, run_number=11, run_attempt=1, status="in_progress")
        third = dict(self.run_info, id=17, run_number=12, run_attempt=1)
        self.pages = [[third], [second, self.run_info, old_spike]]
        self.pull()
        self.assertEqual(self.downloads, [15])  # Later success waits.
        second["status"] = "completed"
        self.pull()
        self.pull()
        self.assertEqual(self.downloads, [15, 16, 17])
        self.assertEqual(self.fdroid.call_count, 3)
        self.assertEqual(sorted(loom.entries(self.store / "repo/index-v2.json")), [2032, 2033, 2034, 2035])

    def test_ci_runs_follow_android_runs_despite_lower_numbers(self):
        # ci.yml restarts run numbers at 1; its pushes still come after
        # android.yml's, and a ci.yml run 1 never counts as already published.
        self.pull()
        ci = dict(self.run_info, id=20, run_number=1, path=".github/workflows/ci.yml")
        self.ci_pages = [[ci]]
        self.pull()
        self.assertEqual(self.downloads, [15, 20])
        self.assertEqual(sorted(loom.entries(self.store / "repo/index-v2.json")), [2032, 2033, 2038])
        ledger = json.loads((self.store / ".loom-ui-import.json").read_text())
        self.assertEqual(sorted(ledger["published"]), ["10", "ci.yml:1"])
        # An android.yml-path run listed under ci.yml is refused.
        self.ci_pages = [[dict(ci, id=21, run_number=2, path=".github/workflows/android.yml")]]
        with self.assertRaises(ValueError):
            self.pull()

    def test_failed_push_later_validates_without_downgrade(self):
        self.run_info["conclusion"] = "failure"
        self.pages = [[dict(self.run_info, id=16, run_number=11, conclusion="success"), self.run_info]]
        self.pull()
        self.run_info.update(conclusion="success", run_attempt=2)
        self.pull()
        self.pull()
        self.assertEqual(self.downloads, [16, 15])
        self.assertEqual(sorted(loom.entries(self.store / "repo/index-v2.json")), [2032, 2033, 2034])

    def test_failed_rerun_does_not_hide_successful_attempt(self):
        self.prior_attempts["repos/PetalNet/loom-core/actions/runs/15/attempts/1"] = dict(self.run_info)
        self.run_info.update(conclusion="failure", run_attempt=2)
        self.pull()
        self.pull()
        self.assertEqual(self.artifacts, [f"{loom.ARTIFACT}-attempt-1"])

    def test_update_retry_after_partial_index(self):
        def interrupt(*args, **kwargs):
            self.update(*args, **kwargs)
            raise subprocess.CalledProcessError(1, "fdroid")

        self.fdroid.side_effect = interrupt
        with self.assertRaises(subprocess.CalledProcessError):
            self.pull()
        self.assertFalse((self.store / ".loom-ui-import.json").exists())
        self.fdroid.side_effect = self.update
        self.pull()
        self.assertEqual(self.fdroid.call_count, 2)

    def test_reject_sources(self):
        for key, value in [("event", "pull_request"), ("head_branch", "feature"), ("conclusion", "failure")]:
            with self.subTest(key=key), patch.dict(self.run_info, {key: value}):
                self.pull()
        for key, value in [("head_repository", {"full_name": "fork/loom-core"}), ("path", ".github/workflows/other.yml")]:
            with self.subTest(key=key), patch.dict(self.run_info, {key: value}), self.assertRaises(ValueError):
                self.pull()
        self.assertEqual(self.downloads, [])

    def test_reject_rollback_and_conflicting_code(self):
        for code in [2034, 2033]:
            self.index(code, "f" * 64)
            with self.subTest(code=code), self.assertRaises(ValueError):
                self.pull()
        self.assertFalse(self.target.exists())
        self.fdroid.assert_not_called()

    def test_ci_version_check_and_build_tools_signer_label(self):
        self.cert = f"V2 Signer: certificate SHA-256 digest: {loom.CERT}"
        self.assertEqual(loom.verify(self.target, loom.TOOLS, 33), 2033)
        with self.assertRaises(ValueError):
            loom.verify(self.target, loom.TOOLS, 32)

    def test_verify_apk_identity(self):
        good = self.badging
        for old, new in [(loom.PACKAGE, "dev.petalnet.loom_spike"), ("arm64-v8a", "x86_64"),
                         ("arm64-v8a", "arm64-v8a' 'x86_64"), ("0.1.33", "0.1.1"), ("2033", "33")]:
            self.badging = good.replace(old, new)
            with self.subTest(new=new), self.assertRaises(ValueError):
                self.pull()
        self.badging = good
        for cert in [self.cert.replace(loom.CERT, "bad"), self.cert + "\nSigner #2 certificate SHA-256 digest: bad"]:
            self.cert = cert
            with self.assertRaises(ValueError):
                self.pull()
        self.assertFalse(self.target.exists())
        self.fdroid.assert_not_called()
