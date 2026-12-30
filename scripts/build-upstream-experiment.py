#!/usr/bin/env python3
"""Build the isolated Ghostty 1.4.0 experiment with the signed release shader."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import shutil
import struct
import subprocess
import sys
import tarfile


VERSION = "1.4.0"
COMMIT = "83fb95624b0439ee660c2679b43b38c8b63769cd"
ZIG_VERSION = "0.17.0"
RELEASE_EXECUTABLE_SHA = "4b30ac9b049cdf9eb75b6d8c7764856c2b882de97c688dce8a1b80916b55271b"
SHADER_SHA = "a9cf891d0c945f744e08adcf492ef59f5135307b1ca6331a6afb5d39d574603b"


def run(*arguments, **options):
    return subprocess.run(arguments, check=True, text=True, stdout=sys.stderr, **options)


def output(*arguments, **options):
    return subprocess.check_output(arguments, text=True, **options).strip()


def digest(data):
    return hashlib.sha256(data).hexdigest()


def find_shader(app):
    run("codesign", "--verify", "--deep", "--strict", app)
    executable = (app / "Contents/MacOS/ghostty").read_bytes()
    if digest(executable) != RELEASE_EXECUTABLE_SHA:
        raise ValueError("Expected the signed Ghostty 1.4.0 release executable.")
    header = bytes.fromhex("4d544c4201800200070000810d000000")
    offset = executable.index(header)
    length = struct.unpack_from("<Q", executable, offset + 16)[0]
    shader = executable[offset:offset + length]
    if digest(shader) != SHADER_SHA:
        raise ValueError("The Ghostty Metal shader digest did not match the release.")
    return shader


def stage_dependencies(checkout, scratch, zig, env, downloads):
    manifest = json.loads((checkout / "build.zig.zon.json").read_text())
    downloads.mkdir(parents=True, exist_ok=True)
    package_dir = Path(env["ZIG_LOCAL_PKG_DIR"])
    cache_dir = Path(env["ZIG_GLOBAL_CACHE_DIR"])
    run(zig, "fetch", "--help", env=env, cwd=scratch)

    def stage(item):
        key, dependency = item
        cached_archive = cache_dir / "p" / (key + ".tar.gz")
        if not cached_archive.exists():
            url = dependency["url"]
            if not url.startswith("git+"):
                archive = downloads / url.rsplit("/", 1)[-1]
                run("curl", "--fail", "--silent", "--show-error", "--location",
                    "--retry", "2", "-o", archive, url)
                url = archive
            fetched = output(zig, "fetch", url, env=env, cwd=scratch)
            if fetched != key:
                raise ValueError(f"Dependency hash mismatch for {dependency['name']}.")

        # Zig 0.17 stores packages under their hash. Tar downloads can retain
        # the original tarball's top-level directory inside that hash directory.
        with tarfile.open(cached_archive) as archive:
            paths = [entry.name.split("/") for entry in archive.getmembers() if entry.isfile()]
        if not paths or any(path[0] != key or len(path) < 2 for path in paths):
            raise ValueError(f"Unexpected cache layout for {dependency['name']}.")
        nested = len({path[1] for path in paths}) == 1 and all(len(path) > 2 for path in paths)
        dest = package_dir / key
        dest.mkdir(parents=True, exist_ok=True)
        run("tar", "-xzf", cached_archive, "--strip-components", "2" if nested else "1", "-C", dest)

    with ThreadPoolExecutor(max_workers=6) as pool:
        list(pool.map(stage, manifest.items()))


def stage_source(checkout, scratch, shader):
    shutil.copytree(checkout, scratch, dirs_exist_ok=True, ignore=shutil.ignore_patterns(
        ".git", ".zig-cache", "zig-cache", "zig-pkg", "zig-out", "GhosttyKit.xcframework"
    ))
    (scratch / "Nomoo-Ghostty-1.4.0.metallib").write_bytes(shader)

    shared = scratch / "src/build/SharedDeps.zig"
    source = shared.read_text()
    start = source.index("    // Update our metallib\n")
    end = source.index("\n    // Change our config", start)
    shared.write_text(source[:start] + """    self.metallib = if (target.result.os.tag == .macos) ml: {
        const step = try b.allocator.create(MetallibStep);
        step.* = .{
            .step = b.step("nomoo-precompiled-shader", "Use the shader in the Ghostty 1.4.0 release"),
            .output = b.path("Nomoo-Ghostty-1.4.0.metallib"),
        };
        break :ml step;
    } else null;
""" + source[end:])

    build = scratch / "build.zig"
    source = build.read_text()
    before = """        if (!config.target.result.os.tag.isDarwin()) {
            lib_shared.installHeader();"""
    after = """        if (config.target.result.os.tag == .macos) {
            lib_shared.installHeader();
            lib_static.install("libghostty-internal.a");
        } else if (!config.target.result.os.tag.isDarwin()) {
            lib_shared.installHeader();"""
    if source.count(before) != 1:
        raise ValueError("Unexpected upstream static archive install step.")
    build.write_text(source.replace(before, after))


def build_kit(root, app):
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise ValueError("The release-shader experiment requires an Apple Silicon Mac.")

    artifacts = root / ".build"
    artifacts.mkdir(parents=True, exist_ok=True)
    local_zig = artifacts / ("tools/zig-aarch64-macos-" + ZIG_VERSION) / "zig"
    zig = shutil.which(os.environ.get("NOMOO_ZIG", str(local_zig) if local_zig.exists() else "zig"))
    if not zig or output(zig, "version", env=dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(
        artifacts / "global-cache"
    ))) != ZIG_VERSION:
        raise ValueError(f"Set NOMOO_ZIG to a Zig {ZIG_VERSION} executable or add it to PATH.")
    zig = Path(zig).resolve()

    upstream = artifacts / "upstream"
    checkout = upstream / ("ghostty-" + VERSION)
    upstream.mkdir(parents=True, exist_ok=True)
    if not (checkout / ".git").is_dir():
        run("git", "clone", "--depth", "1", "--branch", "v" + VERSION,
            "https://github.com/ghostty-org/ghostty.git", checkout)
    if output("git", "-C", checkout, "rev-parse", "HEAD") != COMMIT or output(
        "git", "-C", checkout, "status", "--porcelain"
    ):
        raise ValueError(f"Expected a clean checkout at Ghostty commit {COMMIT}.")

    scratch = upstream / "ghostty-release-shader"
    stage_source(checkout, scratch, find_shader(app))
    env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(artifacts / "global-cache"),
               ZIG_LOCAL_CACHE_DIR=str(scratch / ".zig-cache"),
               ZIG_LOCAL_PKG_DIR=str(scratch / "zig-pkg"))
    stage_dependencies(checkout, scratch, zig, env, upstream / ("dependencies-" + VERSION))
    flags = [
        "-Dversion-string=" + VERSION, "-Doptimize=ReleaseFast", "-Dtarget=aarch64-macos.13.0",
        "-Dapp-runtime=none", "-Demit-macos-app=false", "-Demit-xcframework=false",
        "-Demit-docs=false", "-Dsentry=false", "-Di18n=false",
    ]
    run(zig, "build", *flags, "-j4", "--summary", "failures", cwd=scratch, env=env)

    kit = artifacts / "kit/GhosttyKit-upstream-release-shader.xcframework"
    arch = "macos-arm64"
    name = "libghostty-internal.a"
    headers = kit / arch / "Headers"
    headers.mkdir(parents=True, exist_ok=True)
    static_library = kit / arch / name
    temporary_archive = static_library.with_suffix(".a.part")
    shutil.copyfile(scratch / "zig-out/lib" / name, temporary_archive)
    temporary_archive.replace(static_library)
    for header in ("ghostty.h", "module.modulemap"):
        shutil.copyfile(checkout / "include" / header, headers / header)
    (kit / "Info.plist").write_bytes(plistlib.dumps({
        "AvailableLibraries": [{
            "BinaryPath": name, "HeadersPath": "Headers", "LibraryIdentifier": arch,
            "LibraryPath": name, "SupportedArchitectures": ["arm64"], "SupportedPlatform": "macos",
        }],
        "CFBundlePackageType": "XFWK", "XCFrameworkFormatVersion": "1.0",
    }))
    record = {
        "engine": "upstream-release-shader-experiment",
        "commit": COMMIT,
        "zig": ZIG_VERSION,
        "sdk": output("xcrun", "--show-sdk-version"),
        "releaseExecutableSHA256": RELEASE_EXECUTABLE_SHA,
        "metalLibrarySHA256": SHADER_SHA,
        "archiveSHA256": digest(static_library.read_bytes()),
        "buildFlags": flags,
    }
    (kit.parent / "upstream-release-shader-provenance.json").write_text(
        json.dumps(record, indent=2) + "\n"
    )
    return kit


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ghostty_app", type=Path, help="path to the signed Ghostty 1.4.0 app")
    arguments = parser.parse_args()
    try:
        print(build_kit(Path(__file__).resolve().parents[1], arguments.ghostty_app.resolve()))
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
