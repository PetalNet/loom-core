"""Pull the public Loom APK; run as the existing F-Droid repository owner."""

import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile


REPOSITORY = "PetalNet/loom-core"
PACKAGE = "dev.petalnet.loom_ui_shell"
CERT = "0b8713556240e67f618d1b3fb260ea21e7061c82c95a1f874891e4c591def87c"
ARTIFACT = "loom-ui-arm64-v8a"
# Workflows that publish the signed APK, oldest first. ci.yml replaced
# android.yml on 2026-12-09; its runs sort after all of android.yml's.
WORKFLOWS = ("android.yml", "ci.yml")
STORE = Path("/home/docker/fdroid")
TOOLS = Path("/home/docker/android-sdk/build-tools/35.0.0")


def output(*args):
    return subprocess.check_output(args, text=True)


def verify(apk, tools, expected=None):
    # The SDK launcher requires /bin/bash, which the NixOS CI runner lacks.
    certs = output("java", "-Xmx256m", "-jar", tools / "lib/apksigner.jar", "verify", "--print-certs", apk)
    # Build-tools versions label the same certificate "Signer #1" or "V2 Signer".
    digests = {line.split("certificate SHA-256 digest: ", 1)[1] for line in certs.splitlines()
               if "certificate SHA-256 digest: " in line and not line.startswith("Source Stamp")}
    if digests != {CERT}:
        raise ValueError("unexpected APK signer set")
    manifest = output(tools / "aapt", "dump", "badging", apk)
    package = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", manifest, re.M)
    if not package or package[1] != PACKAGE or "native-code: 'arm64-v8a'" not in manifest.splitlines():
        raise ValueError("unexpected package or ABI")
    code = int(package[2])
    n = code - 2000
    if n < 32 or package[3] != f"0.1.{n}" or (expected is not None and expected != n):
        raise ValueError("unexpected APK version")
    return code


def digest(path):
    with path.open("rb") as stream:
        h = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
        return h.hexdigest()


def entries(index):
    packages = json.loads(index.read_text())["packages"]
    result = {}
    for v in packages.get(PACKAGE, {}).get("versions", {}).values():
        code, sha = v["manifest"]["versionCode"], v["file"]["sha256"]
        if result.setdefault(code, sha) != sha:
            raise ValueError(f"conflicting hashes for code {code} in {index}")
    return result


def run_key(workflow, number):
    """The ledger key: android.yml runs keep their bare run numbers."""
    return str(number) if workflow == WORKFLOWS[0] else f"{workflow}:{number}"


def order(key):
    """Pushes in order: by workflow, then by that workflow's run_number."""
    workflow, _, number = key.rpartition(":")
    return WORKFLOWS.index(workflow or WORKFLOWS[0]), int(number)


def import_pending(store, tools, check, first_run):
    # Unfiltered: GitHub caps filtered searches at 1000 runs. The workflow's
    # run_number orders pushes independently of completion time and attempts.
    # --first-run is android.yml's; every ci.yml run comes after it.
    runs = {}
    listed = 0
    for workflow in WORKFLOWS:
        query = f"repos/{REPOSITORY}/actions/workflows/{workflow}/runs?per_page=100"
        try:
            pages = json.loads(output("gh", "api", "--hostname", "github.com", "--paginate", "--slurp", query))
        except subprocess.CalledProcessError:
            # A workflow not on main (ci.yml before it lands, android.yml
            # once its file is gone) has no runs to import. When every
            # listing fails, something else is wrong.
            continue
        listed += 1
        runs.update({run_key(workflow, r["run_number"]): (workflow, r) for page in pages for r in page["workflow_runs"]
                     if (workflow != WORKFLOWS[0] or r["run_number"] >= first_run)
                     and r["head_branch"] == "main" and r["event"] == "push"})
    if not listed:
        raise RuntimeError("cannot list any Loom workflow's runs")
    state = store / ".loom-ui-import.json"
    ledger = json.loads(state.read_text()) if state.exists() else {"first_run": first_run, "published": {}}
    if first_run < 1 or ledger["first_run"] != first_run:
        raise ValueError("invalid or changed first delivery run number")
    published = ledger["published"]
    active = entries(store / "repo/index-v2.json")
    highest = max(active)
    if highest < 2032:
        raise ValueError("unexpected public index baseline")
    if published:
        last, sha = max(published.values())
        if highest < last or (highest == last and active[last] != sha):
            raise ValueError("public index regressed since last import")

    for key, (workflow, run) in sorted(runs.items(), key=lambda item: order(item[0])):
        number = run["run_number"]
        if key in published:  # A rerun is not a new push.
            continue
        if (run["head_repository"]["full_name"], run["path"]) != (REPOSITORY, f".github/workflows/{workflow}"):
            raise ValueError("unexpected workflow provenance")
        attempt = run["run_attempt"]
        result = run
        while result["status"] != "completed" or result["conclusion"] != "success":
            attempt -= 1
            if not attempt:
                break
            # A failed rerun must not hide a previously validated push.
            endpoint = f"repos/{REPOSITORY}/actions/runs/{run['id']}/attempts/{attempt}"
            result = json.loads(output("gh", "api", "--hostname", "github.com", endpoint))
        if not attempt:
            if run["status"] != "completed":
                print(f"Waiting for {workflow} main push run #{number}")
                break
            continue  # Reconsider if a later attempt succeeds.
        code, sha = import_run(store, tools, check, run, key, attempt, active, published)
        active[code] = sha
        published[key] = [code, sha]
        if not check:
            pending = state.with_suffix(".tmp")
            pending.write_text(json.dumps(ledger))
            pending.replace(state)


def import_run(store, tools, check, run, key, attempt, active, published):
    run_id = [int(run["id"]), attempt]
    highest = max(active)

    with tempfile.TemporaryDirectory(dir=store, prefix=".loom-ui-") as tmp:
        stage = Path(tmp)
        output("gh", "run", "download", str(run_id[0]), "-R", f"github.com/{REPOSITORY}",
               "-n", f"{ARTIFACT}-attempt-{attempt}", "-D", stage)
        apk = stage / f"{ARTIFACT}.apk"
        if list(stage.iterdir()) != [apk] or not apk.is_file() or apk.is_symlink():
            raise ValueError("unexpected artifact contents")
        code, sha = verify(apk, tools), digest(apk)
        later = [c for k, (c, _) in published.items() if order(k) > order(key)]
        earlier = [c for k, (c, _) in published.items() if order(k) < order(key)]
        if code <= max([2032, *earlier]) or (later and code >= min(later)) or (code < highest and not later):
            raise ValueError(f"refusing out-of-sequence version: index {highest}, candidate {code}")
        archive = store / "archive/index-v2.json"
        archived = entries(archive) if archive.exists() else {}
        if any(index.get(code, sha) != sha for index in (active, archived)):
            raise ValueError(f"conflicting indexed APK at {code}")
        target = store / "repo" / f"{PACKAGE}_{code}.apk"
        retired = store / "archive" / target.name
        for path in (target, retired):
            if path.exists() and digest(path) != sha:
                raise ValueError(f"conflicting APK at {path}")
        print(f"Run {run_id} ({run['head_sha']}): verified {PACKAGE} {code}, SHA-256 {sha}", flush=True)
        if check:
            return code, sha
        if code not in active and code not in archived and not target.exists() and not retired.exists():
            apk.chmod(0o644)
            os.link(apk, target)  # Atomic and no overwrite; stage on the same filesystem.
        # Retry even when the file/index exists: update may previously have failed
        # after writing the JSON but before signing the index for clients.
        subprocess.run([store / ".venv/bin/fdroid", "update"], cwd=store, stdin=subprocess.DEVNULL, check=True)
        updated = entries(store / "repo/index-v2.json")
        if updated.get(max(highest, code)) != (active[highest] if code < highest else sha):
            raise ValueError("public index lost its newest verified version")
        if updated.get(code) != sha and not (archive.exists() and entries(archive).get(code) == sha):
            raise ValueError("fdroid update did not index the verified APK")
        return code, sha


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cmd = cli.add_subparsers(dest="command", required=True)
    v = cmd.add_parser("verify", help="verify CI APK before upload")
    v.add_argument("apk", type=Path)
    v.add_argument("tools", type=Path)
    v.add_argument("first_parent_count", type=int)
    i = cmd.add_parser("import-pending")
    i.add_argument("--first-run", required=True, type=int, help="workflow run number of the first release-enabled push")
    i.add_argument("--check", action="store_true", help="validate only, without publishing")
    args = cli.parse_args()
    if args.command == "verify":
        verify(args.apk, args.tools, args.first_parent_count)
    else:
        os.environ["JAVA_HOME"] = "/home/docker/jdk21"
        os.environ["PATH"] = f"/home/docker/jdk21/bin:{TOOLS}:{os.environ['PATH']}"
        with (STORE / ".loom-ui-import.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            import_pending(STORE, TOOLS, args.check, args.first_run)


if __name__ == "__main__":
    main()
