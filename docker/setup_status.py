# SPDX-License-Identifier: GPL-3.0-or-later
"""Publish complete setup snapshots for the web panel."""

import json
import os
import sys
import tempfile
from pathlib import Path


def publish(stage, device, first_run, **progress):
    path = Path(os.environ.get("IDROID_SETUP_STATUS", "/data/setup.json"))
    path.parent.mkdir(parents=True, exist_ok=True)
    out = tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False)
    try:
        with out:
            json.dump(dict(stage=stage, device=device, firstRun=first_run, **progress), out)
        os.replace(out.name, path)
    finally:
        Path(out.name).unlink(missing_ok=True)


if __name__ == "__main__":
    publish(sys.argv[1], sys.argv[2], sys.argv[3] == "true")
