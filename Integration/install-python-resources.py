"""Install only hash-pinned universal pure wheels into the staged app."""
import hashlib
import sys
import zipfile
from email.parser import BytesParser
from pathlib import Path

app, wheels = map(Path, sys.argv[1:])
site = app / "Library/lib/python3.13/site-packages"
assert (site / "matplotlib/__init__.py").is_file()
lock = Path(__file__).with_name("python-ios-pure.lock")
expected = {line.split(":")[-1] for line in lock.read_text().splitlines()}
seen = set()
for path in sorted(wheels.glob("*.whl")):
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    assert digest in expected and digest not in seen, path
    seen.add(digest)
    with zipfile.ZipFile(path) as wheel:
        names = wheel.namelist()
        meta = BytesParser().parsebytes(wheel.read(next(n for n in names if n.endswith(".dist-info/WHEEL"))))
        assert meta["Root-Is-Purelib"].lower() == "true"
        assert all(t.endswith("-none-any") for t in meta.get_all("Tag"))
        assert any("license" in n.lower() or "copying" in n.lower() for n in names), path
        for name in names:
            if ".data/data/share/man/" in name:
                target = app / "man" / name.split(".data/data/share/man/")[1]
                assert target.resolve().is_relative_to((app / "man").resolve())
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(wheel.read(name))
                continue
            target = site / name
            assert target.resolve().is_relative_to(site.resolve())
            assert ".data/" not in name and target.suffix not in {".dll", ".dylib", ".so", ".pyd", ".exe"}
            if not name.endswith("/"):
                data = wheel.read(name)
                if target.exists():
                    assert target.read_bytes() == data, target
                else:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes(data)
        print(path.name, digest)
assert seen == expected
for module in ("matplotlib", "PIL", "numpy", "contourpy", "kiwisolver", "packaging", "cycler",
               "fontTools", "pyparsing", "dateutil"):
    assert (site / module / "__init__.py").is_file(), module
assert (site / "six.py").is_file()
links = list(site.rglob("*.fwork"))
assert links
for link in links:
    binary = app / link.read_text().strip()
    assert binary.resolve().is_relative_to((app / "Frameworks").resolve()) and binary.is_file(), link
print(f"Verified {len(links)} native extension paths")
