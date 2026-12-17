"""Prime an empty Pub cache from verified public archives, never installed trees."""

import hashlib
import os
import re
import subprocess
import tarfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

# Recognise only canonical hosted entries in the generated lock. Pub handles
# SDK, path and any unfamiliar entries itself under --enforce-lockfile.
PUBLIC = re.compile(
    r'^  ([a-zA-Z0-9_]+):\n'
    r'    dependency: [^\n]+\n'
    r'    description:\n'
    r'      name: \1\n'
    r'      sha256: "?([a-f0-9]{64})"?\n'
    r'      url: "https://pub\.dev"\n'
    r'    source: hosted\n'
    r'    version: "([0-9]+\.[0-9]+\.[0-9]+[a-zA-Z0-9.+-]*)"$',
    re.MULTILINE,
)


def install(entry):
    name, digest, version = entry
    package = f"{name}-{version}"
    downloads = Path(os.environ["RUNNER_TEMP"]) / "guidecast-packages"
    downloads.mkdir(exist_ok=True)
    archive = downloads / f"{digest}.tar.gz"
    if downloads.is_symlink() or archive.is_symlink():
        raise ValueError("Invalid cache path")
    if not archive.exists():
        subprocess.run([
            "curl", "--proto", "=https", "--proto-redir", "=https", "-fsSL",
            "--retry", "3", f"https://pub.dev/api/archives/{package}.tar.gz",
            "-o", archive,
        ], check=True)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
        raise ValueError("Package archive did not match the lockfile")

    # This layout is for the pinned Dart SDK. Pub still resolves the complete
    # workspace and checks its lockfile on every run.
    cache = Path(os.environ["PUB_CACHE"])
    destination = cache / "hosted" / "pub.dev" / package
    destination.mkdir(parents=True)
    with tarfile.open(archive, "r:gz") as contents:
        contents.extractall(destination, filter="data")
    hashes = cache / "hosted-hashes" / "pub.dev"
    hashes.mkdir(parents=True, exist_ok=True)
    (hashes / f"{package}.sha256").write_text(digest)


if __name__ == "__main__":
    entries = PUBLIC.findall(Path("pubspec.lock").read_text())
    with ThreadPoolExecutor(max_workers=6) as pool:
        list(pool.map(install, entries))
    print(f"Verified {len(entries)} public package archives")
