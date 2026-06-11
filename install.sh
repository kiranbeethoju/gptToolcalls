#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PYTHON="${PYTHON:-python3}"

echo "==> Creating virtualenv at $ROOT/.venv"
"$PYTHON" -m venv .venv
# shellcheck disable=SC1091
source .venv/bin/activate

echo "==> Upgrading pip"
pip install --upgrade pip setuptools wheel

echo "==> Installing application dependencies"
pip install -r requirements.txt

echo "==> Done. Activate with: source .venv/bin/activate"
echo "==> Build sandbox image (optional, for run_code):"
echo "    docker build -t localgpt-sandbox:latest -f deploy/Dockerfile.sandbox ."
