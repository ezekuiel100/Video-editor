"""Build an application-local Python + SAM2 bundle from the tested dev runtime.

Run through fetch-cutout.ps1. No virtualenv or user-cache paths are shipped.
Downloads happen on the build machine, never on the installed application's
first run. The bundle is published only after real, offline segmentation passes.
"""
import hashlib
import importlib.metadata as metadata
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import zipfile

from packaging.requirements import Requirement
from packaging.utils import canonicalize_name

ROOT = Path(__file__).resolve().parent.parent
DIST = ROOT / "dist"
OUTPUT = DIST / "cutout-bundle"
PYTHON_VERSION = "3.12.10"
ROOT_PACKAGES = ("transformers", "torch", "torchvision", "Pillow", "numpy")
# Pin the exact checkpoints used and tested by this editor.
MODELS = {
    "fast": ("facebook/sam2.1-hiera-tiny", "de431c4043854a71d8101e17995dfe596bf101a5"),
    "detailed": ("facebook/sam2.1-hiera-base-plus", "b7320756a13354e7530a63935656d35b2f91a290"),
}


def distributions():
    pending = list(ROOT_PACKAGES)
    found = {}
    while pending:
        dist = metadata.distribution(pending.pop())
        name = canonicalize_name(dist.metadata["Name"])
        if name in found:
            continue
        found[name] = dist
        if not dist.files:
            raise RuntimeError(f"Distribution without a file manifest: {name}")
        for requirement in dist.requires or []:
            dep = Requirement(requirement)
            if dep.marker is not None and not dep.marker.evaluate({"extra": ""}):
                continue
            installed = metadata.version(dep.name)
            if dep.specifier and not dep.specifier.contains(installed):
                raise RuntimeError(f"Incompatible build dependency: {dep}, installed {installed}")
            pending.append(dep.name)
    return found


def remove_staging(path):
    # Recursive removal is restricted to our generated staging/backup in dist.
    path = path.resolve()
    if path.parent != DIST.resolve() or not path.name.startswith(".cutout-bundle-"):
        raise RuntimeError(f"Refusing to remove outside the bundle staging area: {path}")
    shutil.rmtree(path)


def download(url, destination):
    partial = destination.with_suffix(destination.suffix + ".partial")
    try:
        with urllib.request.urlopen(url, timeout=60) as response, partial.open("wb") as out:
            shutil.copyfileobj(response, out)
        partial.replace(destination)
    finally:
        partial.unlink(missing_ok=True)


def verify(bundle):
    subprocess.run([
        str(bundle / "cutout-runtime" / "python.exe"), "-B",
        str(ROOT / "cutout" / "verify_bundle.py"), "--root", str(bundle),
        "--ffmpeg", str(DIST / "ffmpeg.exe"),
    ], check=True, cwd=DIST)


def main():
    if sys.platform != "win32" or sys.version_info[:2] != (3, 12):
        raise RuntimeError("Build the bundle with 64-bit Python 3.12 and setup-cutout.ps1 dependencies")
    import struct
    if struct.calcsize("P") != 8:
        raise RuntimeError("64-bit Python is required")
    deps = distributions()
    identity = {
        "python": PYTHON_VERSION,
        "packages": {name: dist.version for name, dist in sorted(deps.items())},
        "models": MODELS,
        "sources": {name: hashlib.sha256((ROOT / "cutout" / name).read_bytes()).hexdigest()
                    for name in ("worker.py", "bundle.py", "verify_bundle.py")},
    }
    identity = json.loads(json.dumps(identity))
    manifest = OUTPUT / "bundle.json"
    if manifest.is_file() and json.loads(manifest.read_text("utf-8")) == identity:
        print("Bundle unchanged; checking offline execution...", flush=True)
        verify(OUTPUT)
        return
    DIST.mkdir(exist_ok=True)
    archive = DIST / f"python-{PYTHON_VERSION}-embed-amd64.zip"
    if not archive.is_file():
        print("Downloading embedded Python...", flush=True)
        download(f"https://www.python.org/ftp/python/{PYTHON_VERSION}/{archive.name}", archive)
    staging = Path(tempfile.mkdtemp(prefix=".cutout-bundle-stage-", dir=DIST))
    try:
        runtime = staging / "cutout-runtime"
        runtime.mkdir()
        with zipfile.ZipFile(archive) as z:
            z.extractall(runtime)
        (runtime / "python312._pth").write_text(
            "python312.zip\n.\nLib/site-packages\n../cutout\nimport site\n", encoding="ascii")
        packages = runtime / "Lib" / "site-packages"
        packages.mkdir(parents=True)
        for name, dist in sorted(deps.items()):
            print(f"Bundling {name} {dist.version}...", flush=True)
            for entry in dist.files:
                # Wheel launchers live outside site-packages and are not used.
                if entry.is_absolute() or ".." in entry.parts or "__pycache__" in entry.parts or entry.suffix == ".pyc":
                    continue
                src, dest = Path(dist.locate_file(entry)), packages / entry
                if not src.is_file():
                    raise RuntimeError(f"Missing installed dependency file: {src}")
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src, dest)
        models = staging / "cutout" / "models"
        models.mkdir(parents=True)
        from huggingface_hub import snapshot_download
        for quality, (repo, revision) in MODELS.items():
            print(f"Bundling {repo}...", flush=True)
            try:
                snapshot = snapshot_download(repo, revision=revision, local_files_only=True)
            except OSError:
                snapshot = snapshot_download(repo, revision=revision,
                    allow_patterns=["*.json", "*.safetensors", "LICENSE*", "NOTICE*", "README.md"])
            target = models / quality
            target.mkdir()
            for src in Path(snapshot).iterdir():
                if src.suffix in (".json", ".safetensors") or src.name in ("LICENSE", "LICENSE.txt", "NOTICE", "README.md"):
                    shutil.copy2(src, target / src.name)
            for required in ("config.json", "preprocessor_config.json", "model.safetensors"):
                if not (target / required).is_file():
                    raise RuntimeError(f"Incomplete model: {repo}/{required}")
        # Include the upstream model license with both checkpoints.
        license_path = DIST / "LICENSE-sam2.txt"
        if not license_path.is_file():
            download("https://raw.githubusercontent.com/facebookresearch/sam2/main/LICENSE", license_path)
        shutil.copy2(license_path, models / "LICENSE-sam2.txt")
        for name in ("worker.py", "verify_bundle.py"):
            shutil.copy2(ROOT / "cutout" / name, staging / "cutout" / name)
        (staging / "bundle.json").write_text(json.dumps(identity, indent=2) + "\n", encoding="utf-8")
        verify(staging)
        backup = None
        if OUTPUT.exists():
            backup = DIST / (".cutout-bundle-backup-" + staging.name.rsplit("-", 1)[-1])
            OUTPUT.rename(backup)
        try:
            staging.rename(OUTPUT)
        except OSError:
            if backup is not None:
                backup.rename(OUTPUT)
            raise
        if backup is not None:
            remove_staging(backup)
        size = sum(p.stat().st_size for p in OUTPUT.rglob("*") if p.is_file())
        print(f"Offline bundle ready: {OUTPUT} ({size / 2**30:.2f} GiB)", flush=True)
    finally:
        if staging.exists():
            remove_staging(staging)


if __name__ == "__main__":
    main()
