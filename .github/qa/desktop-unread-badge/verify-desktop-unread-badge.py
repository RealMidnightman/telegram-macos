#!/usr/bin/env python3
"""Run exact stock and patched native XCTest suites; never rewrite fixtures."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys

PIN = "9c642a9ab1a6ee0df83878376c93fa9ea898ca42"
PATCH_SHA = "5f0379ec46ec276c4e1e1476de1375d18b11dc43d5b211361a534ef06a39ccc1"
PKG = Path("packages/PlatformServices")
HASHES = {
    "Package.swift": "53811d66c6ec6c9d6a57219e78ad67a5f87a88663a43c756af8600c6eb8a92e4",
    "Sources/PlatformLinux/LinuxLauncherBadge.swift": "b3b6270f9e9fabfb4554222bcc522ff770abd34cacd39f1a09bffb61e58bcd19",
    "Sources/PlatformWindows/WindowsTaskbarBadge.swift": "019dfebf29ac8a82e6bde81ff0d9279a152aaf71ac4cf7a84724d89be5a6b0e4",
    "Tests/PlatformLinuxTests/LinuxApplicationTests.swift": "7136ebe5a856775cb9c59da341029ef82aac30d13fd34d7627b866d636523286",
    "Tests/PlatformWindowsTests/WindowsTaskbarBadgeTests.swift": "0c5573ce8693a5914b326f9d4b231a4c0a47deb0dd5502b978871660563b9d4d",
}
EXPECTED = {
    "Linux": ("PlatformLinuxTests.LinuxApplicationTests", {
        "testLauncherTracksHostBadgeAndClearsOnExit",
        "testLauncherRetriesFailuresAndCoalescesReentrantChanges",
        "testLauncherSignalWireFormat",
        "testDesktopRequests",
    }),
    "Windows": ("PlatformWindowsTests.WindowsTaskbarBadgeTests", {
        "testANewTaskbarButtonGetsTheBadge",
        "testANewTaskbarButtonDoesNotWaitForTheReplyOfTheOldOne",
        "testARefusedBadgeIsSentAgainOnlyOnRequest",
        "testAButtonCreatedWhileTheBadgeIsSetGetsItToo",
    }),
}
ALLOWED = {
    str(PKG / "Sources/PlatformLinux/LinuxLauncherBadge.swift"),
    str(PKG / "Sources/PlatformWindows/WindowsTaskbarBadge.swift"),
    str(PKG / "Sources/PlatformServices/DesktopUnreadBadge.swift"),
}
ALLOWED = {x.replace(os.sep, "/") for x in ALLOWED}
ANSI = re.compile(r"\x1b\[[0-9;]*m")
CASE = re.compile(r"""Test Case ['"](?:-\[)?([\w.]+)[. ](test\w+)\]?['"] (passed|failed|skipped)\b""")
LIST = re.compile(r"^([\w.]+)/(test\w+)\s*$", re.M)


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def run_logged(command, path):
    print("+", subprocess.list2cmdline([str(i) for i in command]), flush=True)
    with path.open("w", encoding="utf-8") as out:
        proc = subprocess.Popen([str(x) for x in command], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, encoding="utf-8", errors="replace")
        for line in proc.stdout:
            out.write(line)
            print(line, end="", flush=True)
        code = proc.wait()
    if code:
        raise SystemExit(f"{command[0]} failed ({code}); see {path.name}")
    return ANSI.sub("", path.read_text(encoding="utf-8"))


def discovery(log):
    items = LIST.findall(log)
    assert items, "nothing discovered"
    assert len(items) == len(set(items)), "duplicate discovered tests"
    return set(items)


def outcomes(log, discovered):
    observed = {}
    for cls, method, status in CASE.findall(log):
        matches = [k for k in discovered if k[1] == method and (k[0] == cls or k[0].rsplit(".", 1)[-1] == cls)]
        assert len(matches) == 1, ("unexpected/ambiguous execution", cls, method, matches)
        key = matches[0]
        assert key not in observed, ("duplicate execution", key)
        assert status != "failed", ("test failure", key)
        observed[key] = status
    assert observed.keys() == discovered, ("missing tests", discovered - observed.keys())
    assert re.search(r"Executed [1-9][0-9]* tests?, with (?:[0-9]+(?: tests?)? skipped and )?0 failures", log), "no nonzero successful XCTest summary"
    return observed


def execute(phase, platform, scratch_root, proof):
    args = ["--package-path", str(PKG), "--scratch-path", str(scratch_root / phase)]
    flags = ["-Xcxx", "-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH", "--disable-index-store"] if platform == "Windows" else []
    cls, methods = EXPECTED[platform]
    manifest = subprocess.check_output(["swift", "package", "--package-path", str(PKG), "dump-package"], text=True, encoding="utf-8")
    (proof / f"{phase}-manifest.json").write_text(manifest, encoding="utf-8")
    graph = json.loads(manifest)
    targets = {t["name"] for t in graph["targets"]}
    required = {"PlatformServices", "PlatformServicesTests", "PlatformWindows", "PlatformWindowsTests"}
    if platform == "Linux":
        required |= {"PlatformLinux", "PlatformLinuxTests"}
    assert required <= targets, ("stock package graph missing", required - targets)
    run_logged(["swift", "build", "--build-tests", *args, "-j", "4", *flags], proof / f"{phase}-build.log")
    listed = discovery(run_logged(["swift", "test", "list", "--skip-build", *args, *flags], proof / f"{phase}-list.log"))
    target = {(c, m) for c, m in listed if c == cls}
    assert target == {(cls, m) for m in methods}, ("targeted discovery mismatch", target, methods)
    target_log = run_logged(["swift", "test", "--skip-build", *args, *flags, "--filter", cls.rsplit(".", 1)[-1]], proof / f"{phase}-targeted.log")
    target_results = outcomes(target_log, target)
    assert set(target_results.values()) == {"passed"}, ("targeted tests must all pass", target_results)
    full = outcomes(run_logged(["swift", "test", "--skip-build", *args, *flags], proof / f"{phase}-full.log"), listed)
    assert all(full[key] == "passed" for key in target), ("targeted tests missing or skipped in full suite", target)
    report = {f"{c}/{m}": status for (c, m), status in sorted(full.items())}
    (proof / f"{phase}-results.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(f"{phase} {platform}: targeted {len(target)} passed; full {sum(x == 'passed' for x in full.values())}/{len(full)} passed, {sum(x == 'skipped' for x in full.values())} skipped", flush=True)
    return full


def main():
    platform, patch_arg, scratch_arg, proof_arg = sys.argv[1:]
    assert platform in EXPECTED, platform
    patch, scratch, proof = [Path(x).resolve() for x in (patch_arg, scratch_arg, proof_arg)]
    proof.mkdir(parents=True, exist_ok=True)
    scratch.mkdir(parents=True, exist_ok=True)
    assert git("rev-parse", "HEAD") == PIN
    assert not git("status", "--porcelain", "--untracked-files=no"), "tracked checkout dirty"
    assert digest(patch) == PATCH_SHA, "unreviewed patch"
    for rel, expected in HASHES.items():
        assert digest(PKG / rel) == expected, ("stock source mismatch", rel)
    verify_version = run_logged(["swift", "--version"], proof / "toolchain.log")
    assert "Swift version 6.4.4" in verify_version
    assert re.search(r"x86_64.*" + ("linux" if platform == "Linux" else "windows"), verify_version, re.I), verify_version
    before = execute("stock", platform, scratch, proof)
    git("apply", "--check", str(patch))
    git("apply", "--index", str(patch))
    git("diff", "--cached", "--check")
    changed = set(git("diff", "--cached", "--name-only").splitlines())
    assert changed == ALLOWED, ("out-of-scope changes", changed)
    for rel, expected in HASHES.items():
        if rel.startswith("Tests/") or rel == "Package.swift":
            assert digest(PKG / rel) == expected, ("test or manifest modified", rel)
    stats = git("diff", "--cached", "--numstat").splitlines()
    added, removed = 0, 0
    for row in stats:
        ins, dels, path = row.split("\t", 2)
        assert path in ALLOWED, row
        added += int(ins)
        removed += int(dels)
    assert added < removed, ("production not net-negative", added, removed)
    diff = git("diff", "--cached", "--no-ext-diff", "--")
    assert not re.search(r"^\+\s*#if\b", diff, re.M), "new platform conditional"
    (proof / "diff.txt").write_text(diff + "\n", encoding="utf-8")
    (proof / "diff-stat.txt").write_text("\n".join(stats) + f"\nNet lines removed: {removed-added}\n", encoding="utf-8")
    after = execute("patched", platform, scratch, proof)
    assert after == before, ("different full-suite outcome or discovery", before.keys() ^ after.keys(),
                             [key for key in before.keys() & after.keys() if before[key] != after[key]])
    success = f"Native baseline/patch parity proven. {removed-added} production lines removed."
    print(success, flush=True)
    (proof / "native-parity.txt").write_text(success + "\n", encoding="utf-8")
    # Run unmodified official graph linter only after recording native results.
    # A missing independent gitlink is a genuine lint blocker, not a test pass.
    run_logged([sys.executable, "-B", "tools/lint-deps"], proof / "lint-deps.log")


if __name__ == "__main__":
    main()
