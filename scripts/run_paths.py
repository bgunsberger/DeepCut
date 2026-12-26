"""Shared artifact location for the command line and standalone app."""
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = Path(os.environ.get("DOUBLESHARP_OUTPUT_DIR") or ROOT / "output/sharp-multiview")
