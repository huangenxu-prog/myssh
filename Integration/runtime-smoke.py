"""Execute with the bundled iOS Python. Leave receipts in Documents."""
import json
import os
import sys
import traceback
from pathlib import Path

documents = Path(__file__).resolve().parent
(documents / "preview2-python-started.json").write_text(json.dumps({
    "python": sys.version, "cwd": os.getcwd(), "home": str(Path.home()),
    "path": sys.path, "script": str(Path(__file__).resolve())
}, indent=2))
try:
    import numpy as np
    import matplotlib
    matplotlib.use("Agg")
    from matplotlib import pyplot as plt
    from PIL import Image
    points = np.arange(5)
    plt.plot(points, points ** 2)
    png = documents / "preview2-test.png"
    plt.savefig(png)
    plt.close()
    with Image.open(png) as img:
        assert img.format == "PNG" and min(img.size) > 100
        img.load()
    receipt = dict(ok=True, python=sys.version, numpy=np.__version__, matplotlib=matplotlib.__version__,
                   path=sys.path, home=os.getenv("PYTHONHOME"), png=png.stat().st_size)
except Exception:
    receipt = dict(ok=False, error=traceback.format_exc(), path=sys.path)
(documents / "preview2-runtime.json").write_text(json.dumps(receipt, indent=2))
assert receipt["ok"], receipt
