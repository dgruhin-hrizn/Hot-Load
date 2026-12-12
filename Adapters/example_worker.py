"""Minimal v1 adapter reference worker for the local compatibility check."""
import os
from pathlib import Path
import time
from gpucoord import Client

root = Path(os.environ["GPU_COORDINATOR_ROOT"])
role = "cpu" if os.environ["HOT_LOAD_TEST_RESOURCE"] == "cpu" else "client"
with Client(os.environ["GPU_COORDINATOR_ID"], root, role) as client:
    while not (root/"stop").exists():
        (root/"pending").write_text(str(client.budget() or 100))
        (root/"pending").replace(root/"observed")
        with client.batch():
            time.sleep(.005)  # replace with bounded work and a completion barrier
