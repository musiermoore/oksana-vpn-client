#!/usr/bin/env python3
"""Derive a release plan from the checked-out version, never arbitrary tag text."""
import os

from release_version import release_version


def release_plan(name, build, ref_type, ref_name, platform="", requested_version="", windows_mode=""):
    if ref_type == "tag":
        platform = next((p for p in ("android", "windows")
                         if ref_name == f"{p}-v{name}"), None)
        if platform is None:
            raise ValueError(f"Platform tag must match android-v{name} or windows-v{name}")
    elif ref_type == "branch" and ref_name == "main":
        platform = platform or "all"
    else:
        raise ValueError("Run releases from main or an exact main-history release tag.")
    if platform not in ("all", "android", "windows"):
        raise ValueError("Choose all, android or windows.")
    if requested_version and requested_version not in (name, f"v{name}"):
        raise ValueError(f"Requested version must match app/pubspec.yaml ({name}).")
    mode = windows_mode or "unsigned-manual"
    if mode not in ("unsigned-manual", "signed"):
        raise ValueError("Choose unsigned-manual or signed Windows mode.")
    return {
        "platform": platform,
        "version": name,
        "build": build,
        "android_tag": f"android-v{name}" if platform in ("all", "android") else "",
        "windows_tag": f"windows-v{name}" if platform in ("all", "windows") else "",
        "common_tag": f"v{name}",
        "windows_mode": mode,
        "manifest_url": "https://raw.githubusercontent.com/musiermoore/oksana-vpn-client/update-feed/platforms.json",
    }


if __name__ == "__main__":
    name, build = release_version()
    plan = release_plan(
        name, build, os.environ["GITHUB_REF_TYPE"], os.environ["GITHUB_REF_NAME"],
        os.environ.get("REQUESTED_PLATFORM", ""), os.environ.get("REQUESTED_VERSION", ""),
        os.environ.get("REQUESTED_WINDOWS_MODE", ""),
    )
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        for key, value in plan.items():
            print(f"{key}={value}", file=out)
