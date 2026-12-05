#!/usr/bin/env python3
"""Compile pilot: namespace one conflicting BoringSSL C struct tag.

Both Swift packages already namespace their function symbols. Their public C
struct tags can nevertheless be merged by Clang when imported by one Swift
target. Do not suppress the ODR check or modify field layout/crypto logic.
Only apply this to the exact versions diagnosed in run 47494087558.
"""
import json
import pathlib
import re
import subprocess
import stat
import sys

checkouts = pathlib.Path(sys.argv[1]).resolve()
crypto = checkouts / "swift-crypto"
ssl = checkouts / "swift-nio-ssl"
def require_tag(repo, version):
    head = subprocess.check_output(["git", "-C", str(repo), "rev-parse", "HEAD"], text=True).strip()
    tag = subprocess.check_output(["git", "-C", str(repo), "rev-parse", version + "^{commit}"], text=True).strip()
    if head != tag:
        raise SystemExit(f"Unexpected {repo.name} revision: {head}; review manually")
require_tag(crypto, "3.15.1")
require_tag(ssl, "2.37.8")
tag = "evp_cipher_ctx_st"
renamed = "myssh_ccrypto_evp_cipher_ctx_st"
c_header = crypto / "Sources/CCryptoBoringSSL/include/CCryptoBoringSSL_cipher.h"
n_header = ssl / "Sources/CNIOBoringSSL/include/CNIOBoringSSL_cipher.h"
assert "int poisoned;" in c_header.read_text()
assert "int poisoned;" not in n_header.read_text()
pattern = re.compile(r"\b" + tag + r"\b")
changes = []
for path in (crypto / "Sources").rglob("*"):
    if not path.is_file() or path.suffix not in {".h", ".c", ".cc", ".cpp", ".hpp", ".inc", ".swift", ".gyb", ".S"}:
        continue
    old = path.read_text(encoding="utf-8")
    new, count = pattern.subn(renamed, old)
    if count:
        # SwiftPM checkout files are read-only; enable owner writes only on matched files.
        if path.is_symlink():
            raise SystemExit(f"Unexpected symlink: {path}")
        path.chmod(path.stat().st_mode | stat.S_IWUSR)
        path.write_text(new, encoding="utf-8")
        changes.append({"file": str(path.relative_to(crypto)), "count": count})
if not changes or f"struct {renamed}" not in c_header.read_text():
    raise SystemExit("Expected struct tag not renamed")
# Guard the patch: field layout, typedefs and all other text are unchanged.
for item in changes:
    path = crypto / item["file"]
    original = subprocess.check_output(["git", "-C", str(crypto), "show", "HEAD:" + item["file"]], text=True)
    assert path.read_text().replace(renamed, tag) == original
print(json.dumps({"rename": [tag, renamed], "files": changes}, indent=2))
