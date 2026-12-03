#!/usr/bin/env python3
"""Copy document-type declarations from the iOS Info.plist into the tvOS one.

ManicEmuTV's Info.plist must accept the same files as iOS, except the J2ME and
Flash platforms, which tvOS does not ship. iOS stays the source of truth:
CFBundleDocumentTypes and UTExportedTypeDeclarations are filtered and written
onto the tvOS plist during the ManicEmuTV and ManicEmuTVSideload
"Sync tvOS Document Types" build phase.

The ".flash" filename extension on game saves is not the Flash platform and is
kept. Only the platform UTIs public.aoshuang.game.j2me and public.aoshuang.game.flash
are removed.
"""

import json
import os
import plistlib
import subprocess
import sys
from pathlib import Path

SYNCED_KEYS = ("CFBundleDocumentTypes", "UTExportedTypeDeclarations")

# Platform UTIs. Match the whole identifier, not a filename extension: game
# saves declare a ".flash" extension under public.aoshuang.gamesave.
EXCLUDED_IDENTIFIERS = {
    "public.aoshuang.game.j2me",
    "public.aoshuang.game.flash",
}
EXCLUDED_DISPLAY_NAMES = {
    "j2me game",
    "flash game",
}


def repo_root():
    return Path(__file__).resolve().parents[2]


def resolve_plist_paths():
    """Prefer Xcode's SRCROOT. A manual run uses the repo layout."""
    ios_override = os.environ.get("IOS_INFO_PLIST")
    tvos_override = os.environ.get("TVOS_INFO_PLIST")
    if ios_override or tvos_override:
        if not ios_override or not tvos_override:
            fail("IOS_INFO_PLIST and TVOS_INFO_PLIST must be set together")
        return Path(ios_override), Path(tvos_override)

    srcroot = os.environ.get("SRCROOT")
    if srcroot:
        root = Path(srcroot)
        return (
            root / "ManicEmu" / "Resources" / "Info.plist",
            root / "ManicEmuTV" / "Resources" / "Info.plist",
        )

    root = repo_root()
    return (
        root / "ManicEmu" / "ManicEmu" / "Resources" / "Info.plist",
        root / "ManicEmu" / "ManicEmuTV" / "Resources" / "Info.plist",
    )


def fail(message):
    sys.stderr.write(f"error: {message}\n")
    sys.exit(1)


def is_excluded_identifier(value):
    if not isinstance(value, str):
        return False
    identifier = value.strip().lower()
    if identifier in EXCLUDED_IDENTIFIERS:
        return True
    # Future platform UTIs such as public.aoshuang.game.j2me.* stay excluded.
    prefix = "public.aoshuang.game."
    if not identifier.startswith(prefix):
        return False
    platform = identifier[len(prefix):].split(".", 1)[0]
    return platform in {"j2me", "flash"}


def contains_excluded_identifier(value):
    if isinstance(value, str):
        return is_excluded_identifier(value)
    if isinstance(value, list):
        return any(contains_excluded_identifier(item) for item in value)
    if isinstance(value, dict):
        return any(contains_excluded_identifier(item) for item in value.values())
    return False


def is_excluded_entry(entry):
    if contains_excluded_identifier(entry):
        return True
    for key in ("CFBundleTypeName", "UTTypeDescription"):
        name = entry.get(key)
        if isinstance(name, str) and name.strip().lower() in EXCLUDED_DISPLAY_NAMES:
            return True
    return False


def require_array(plist, key, path):
    value = plist.get(key)
    if not isinstance(value, list):
        fail(f"{path} is missing an array for {key}")
    for index, entry in enumerate(value):
        if not isinstance(entry, dict):
            fail(f"{path} {key}[{index}] is not a dictionary")
        assert_json_safe(entry, f"{key}[{index}]")
    return value


def assert_json_safe(value, label):
    # plutil -json can only express the types these declarations actually use.
    if isinstance(value, (str, int, float, bool)):
        return
    if isinstance(value, list):
        for index, item in enumerate(value):
            assert_json_safe(item, f"{label}[{index}]")
        return
    if isinstance(value, dict):
        for key, item in value.items():
            if not isinstance(key, str):
                fail(f"{label} has a non-string key")
            assert_json_safe(item, f"{label}.{key}")
        return
    fail(f"{label} has an unsupported plist type {type(value).__name__}")


def excluded_identifiers_in(entries):
    found = set()

    def walk(value):
        if isinstance(value, str) and is_excluded_identifier(value):
            found.add(value.strip().lower())
        elif isinstance(value, list):
            for item in value:
                walk(item)
        elif isinstance(value, dict):
            for item in value.values():
                walk(item)

    for entry in entries:
        walk(entry)
    return found


def filtered_declarations(ios_plist, ios_path):
    synced = {}
    for key in SYNCED_KEYS:
        entries = require_array(ios_plist, key, ios_path)
        # Both platform UTIs must still exist on iOS. A rename would otherwise
        # be copied to tvOS because the new identifier would no longer match.
        missing = EXCLUDED_IDENTIFIERS - excluded_identifiers_in(entries)
        if missing:
            fail(
                f"{ios_path} {key} is missing {', '.join(sorted(missing))}; "
                "update the exclusion list if the j2me or flash UTI was renamed"
            )
        kept = [entry for entry in entries if not is_excluded_entry(entry)]
        if not kept:
            fail(f"{ios_path} {key} is empty after excluding j2me and flash")
        synced[key] = kept
    return synced


def load_plist(path):
    try:
        return plistlib.loads(path.read_bytes())
    except Exception as exc:
        fail(f"cannot read {path}: {exc}")


def upsert_key(path, key, value):
    data = load_plist(path)
    if data.get(key) == value:
        return False
    command = "-replace" if key in data else "-insert"
    payload = json.dumps(value, ensure_ascii=False, separators=(",", ":"))
    result = subprocess.run(
        ["/usr/bin/plutil", command, key, "-json", payload, str(path)],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        fail(f"plutil failed for {path} key {key}: {detail}")
    return True


def apply_sync(path, synced):
    if not path.is_file():
        return "missing"
    changed = False
    for key, value in synced.items():
        if upsert_key(path, key, value):
            changed = True
    return "updated" if changed else "unchanged"


def built_plist_candidates():
    # Manual runs have no build directory. During an Xcode build, also patch the
    # already-processed plist so this build picks up the sync even when the
    # script runs after Process Info.plist.
    # Both tvOS apps share ManicEmuTV/Resources/Info.plist. Patch the built copy
    # for whichever of them is currently building.
    if os.environ.get("TARGET_NAME") not in {"ManicEmuTV", "ManicEmuTVSideload"}:
        return []
    candidates = []
    build_dir = os.environ.get("TARGET_BUILD_DIR")
    info_path = os.environ.get("INFOPLIST_PATH")
    if build_dir and info_path:
        candidates.append(Path(build_dir) / info_path)
    signing_folder = os.environ.get("CODESIGNING_FOLDER_PATH")
    if signing_folder:
        candidates.append(Path(signing_folder) / "Info.plist")
    unique = []
    seen = set()
    for path in candidates:
        resolved = str(path)
        if resolved in seen:
            continue
        seen.add(resolved)
        unique.append(path)
    return unique


def main():
    ios_path, tvos_path = resolve_plist_paths()
    if not ios_path.is_file():
        fail(f"iOS Info.plist not found: {ios_path}")
    if not tvos_path.is_file():
        fail(f"tvOS Info.plist not found: {tvos_path}")

    synced = filtered_declarations(load_plist(ios_path), ios_path)
    doc_count = len(synced["CFBundleDocumentTypes"])
    uti_count = len(synced["UTExportedTypeDeclarations"])

    source_status = apply_sync(tvos_path, synced)
    built_statuses = []
    for path in built_plist_candidates():
        if path.is_file():
            built_statuses.append((path, apply_sync(path, synced)))

    changed = source_status == "updated" or any(status == "updated" for _, status in built_statuses)
    action = "updated" if changed else "already in sync"
    print(
        f"Sync tvOS document types: {action} "
        f"({doc_count} document types, {uti_count} exported types; excluded j2me, flash)"
    )
    for path, status in built_statuses:
        if status == "updated":
            print(f"Sync tvOS document types: updated built Info.plist {path}")


if __name__ == "__main__":
    main()
