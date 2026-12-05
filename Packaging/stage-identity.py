#!/usr/bin/env python3
"""Prepare an unsigned MySSH identity in a disposable, pinned a-Shell checkout.

This is a source staging check, NOT an install, signing, or data migration test.
"""
import hashlib
import json
import pathlib
import plistlib
import re
import shutil
import sys

myssh = pathlib.Path(sys.argv[1]).resolve()
upstream = pathlib.Path(sys.argv[2]).resolve()
bundle = "com.huangenxu.myssh"
group = "group." + bundle
cloud = "iCloud." + bundle
old_bundle = "$(PRODUCT_BUNDLE_PREFIX:default=AsheKube.app).a-Shell"
old_group = "group.$(APP_GROUP_PREFIX:default=AsheKube).a-Shell"
project = upstream / "a-Shell.xcodeproj/project.pbxproj"
original = project.read_text()
new = original
# Match complete quoted IDs only. Leave mini and noPython identities alone.
mapping = {
    old_bundle: bundle,
    old_bundle + ".a-Shell-Intents": bundle + ".a-Shell-Intents",
    old_bundle + ".a-Shell-IntentsUI": bundle + ".a-Shell-IntentsUI",
}
for old, value in mapping.items():
    before = 'PRODUCT_BUNDLE_IDENTIFIER = "' + old + '";'
    after = 'PRODUCT_BUNDLE_IDENTIFIER = "' + value + '";'
    if new.count(before) != 2:
        raise RuntimeError("Unexpected target configuration count: " + old)
    new = new.replace(before, after)
project.write_text(new)

def read(path):
    return plistlib.loads(path.read_bytes())

def write(path, data):
    path.write_bytes(plistlib.dumps(data, sort_keys=False))

def map_value(value):
    if isinstance(value, str):
        return {
            old_group: group,
            "group.AsheKube.a-Shell": group,
            "iCloud.AsheKube.app.a-Shell": cloud,
            "iCloud." + old_bundle: cloud,
        }.get(value, value)
    if isinstance(value, list):
        return [map_value(x) for x in value]
    if isinstance(value, dict):
        return {map_value(k): map_value(v) for k, v in value.items()}
    return value

for folder, name in [
    ("a-Shell", "a-Shell"),
    ("a-Shell-Intents", "a-Shell-Intents"),
    ("a-Shell-IntentsUI", "a-Shell-IntentsUI"),
]:
    root = upstream / folder
    p = root / "Info.plist"
    info = map_value(read(p))
    if folder == "a-Shell":
        info["CFBundleDisplayName"] = "MySSH"
        info["AppGroupIdentifier"] = group
        # Avoid competing with an installed a-Shell for URL handlers.
        for record in info["CFBundleURLTypes"]:
            record["CFBundleURLName"] = bundle
            record["CFBundleURLSchemes"] = [
                {"ashell": "myssh", "ashellplus": "mysshplus", "ashellpro": "mysshpro"}[scheme]
                for scheme in record["CFBundleURLSchemes"]
            ]
        containers = info.get("NSUbiquitousContainers", {})
        if cloud in containers:
            containers[cloud]["NSUbiquitousContainerName"] = "MySSH"
    else:
        info["CFBundleDisplayName"] = "MySSH"
    write(p, info)
    e = root / (name + ".entitlements")
    entitlements = map_value(read(e))
    assert entitlements["com.apple.security.application-groups"] == [group]
    for key in ("com.apple.developer.icloud-container-identifiers",
                "com.apple.developer.ubiquity-container-identifiers"):
        if key in entitlements:
            assert entitlements[key] == [cloud]
    write(e, entitlements)

# Preserve the actual user-approved icon bytes and asset metadata, not a redraw.
icon_src = myssh / "Sources/Assets.xcassets/AppIcon.appiconset"
icon_dst = upstream / "a-Shell/Assets.xcassets/AppIcon.appiconset"
assert icon_src.is_dir() and icon_dst.is_dir()
manifest = json.loads((icon_src / "Contents.json").read_text())
for image in manifest["images"]:
    if "filename" in image:
        assert (icon_src / image["filename"]).is_file()
shutil.rmtree(icon_dst)
shutil.copytree(icon_src, icon_dst)
def hashes(root):
    return {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in root.rglob("*") if p.is_file()}
assert hashes(icon_dst) == hashes(icon_src)

# Adapt the actual full app's URL dispatch predicates. Keep the upstream
# user activity names for now: changing them requires a separate audit
# of extensions and intent definitions, not a global replacement.
scene = upstream / "a-Shell/SceneDelegate.swift"
text = scene.read_text()
old = '(fileURL.scheme ?? "").hasPrefix("ashell")'
new_predicate = '["myssh", "mysshplus", "mysshpro"].contains(fileURL.scheme ?? "")'
assert text.count(old) == 2
scene.write_text(text.replace(old, new_predicate))

# Report remaining identity-related references for later runtime audit.
references = []
for directory in ("a-Shell", "a-Shell-Intents", "a-Shell-IntentsUI", "Shared"):
    root = upstream / directory
    if not root.exists():
        continue
    for p in sorted(root.rglob("*")):
        if p.is_file() and p.suffix in {".swift", ".m", ".h", ".intentdefinition", ".plist", ".entitlements"}:
            try:
                lines = p.read_text().splitlines()
            except UnicodeDecodeError:
                continue
            for n, line in enumerate(lines, 1):
                if re.search(r'AsheKube\.app\.a-Shell|group\.AsheKube|iCloud\.AsheKube|ashell(?:plus|pro)?://', line):
                    references.append(f"{p.relative_to(upstream)}:{n}: {line.strip()[:200]}")
report = {"bundle_id": bundle, "extensions": list(mapping.values())[1:],
          "app_group": group, "icloud_container": cloud,
          "icon_sha256": hashes(icon_dst),
          "remaining_identity_references": references,
          "unverified": ["provisioning", "same-team keychain migration",
                         "Shortcuts and user activities", "runtime URL handling",
                         "application launch", "device layout"]}
print(json.dumps(report, ensure_ascii=False, indent=2))
