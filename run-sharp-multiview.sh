#!/bin/bash
set -euo pipefail
if [[ $# != 2 ]]; then
  echo 'Usage: ./run-sharp-multiview.sh REFERENCE.jpg SECOND_VIEW.jpg' >&2
  exit 2
fi
# Resolve paths before changing working directory.
first="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
second="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
cd "$(dirname "$0")"
export DOUBLESHARP_OUTPUT_DIR="${DOUBLESHARP_OUTPUT_DIR:-$PWD/output/sharp-multiview}"
mkdir -p "$DOUBLESHARP_OUTPUT_DIR"
export PYTHONUNBUFFERED=1
echo '[DoubleSHARP] Baseline SHARP'
"${DOUBLESHARP_PYTHON:-.venv/bin/python}" scripts/sharp_baseline.py "$first" | tee "$DOUBLESHARP_OUTPUT_DIR/baseline.log"
"${DOUBLESHARP_PYTHON:-.venv/bin/python}" scripts/splat_export.py "$DOUBLESHARP_OUTPUT_DIR/baseline.pt" "$DOUBLESHARP_OUTPUT_DIR/sharp-baseline.splat"
echo '[DoubleSHARP] Estimating two-view depth'
"${DOUBLESHARP_PYTHON:-.venv/bin/python}" scripts/multiview_depth.py "$first" "$second" | tee "$DOUBLESHARP_OUTPUT_DIR/depth.log"
echo '[DoubleSHARP] Reconstructing with two-view depth'
"${DOUBLESHARP_PYTHON:-.venv/bin/python}" scripts/sharp_depth_conditioned.py native | tee "$DOUBLESHARP_OUTPUT_DIR/conditioned-native.log"
echo '[DoubleSHARP] Preparing comparison'
"${DOUBLESHARP_PYTHON:-.venv/bin/python}" scripts/build_sharp_viewer.py
if [[ "$DOUBLESHARP_OUTPUT_DIR" == "$PWD/output/sharp-multiview" ]]; then
  echo 'Comparison: http://127.0.0.1:8873/web/sharp-conditioned-comparison.html'
fi
