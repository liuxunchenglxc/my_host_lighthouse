#!/usr/bin/env python3
"""Run the service supervisor from the repository directory."""

import os
from pathlib import Path

root = Path(__file__).resolve().parent
os.chdir(root)
os.execvp("bash", ["bash", str(root / "setup.sh")])
