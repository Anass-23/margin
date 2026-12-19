#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
cd "$REPO_ROOT"

VENV_DIR="$REPO_ROOT/.venv"
REQ_FILE="$REPO_ROOT/docs/requirements.txt"

# Resolve Python interpreter: explicit DOCS_PYTHON -> existing python3 with deps -> repo .venv
resolve_docs_python() {
    if [ -n "${DOCS_PYTHON:-}" ]; then
        printf '%s\n' "$DOCS_PYTHON"
        return 0
    fi
    if [ -x "$VENV_DIR/bin/python3" ] && "$VENV_DIR/bin/python3" -c "import numpy, scipy, nbformat" >/dev/null 2>&1; then
        printf '%s\n' "$VENV_DIR/bin/python3"
        return 0
    fi
    if command -v python3 >/dev/null 2>&1 && python3 -c "import numpy, scipy, nbformat" >/dev/null 2>&1; then
        command -v python3
        return 0
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        echo "Error: python3 is required to build docs." >&2
        exit 1
    fi
    echo "Bootstrapping Python environment in .venv/ from docs/requirements.txt..." >&2
    if [ ! -x "$VENV_DIR/bin/python3" ]; then
        python3 -m venv "$VENV_DIR"
    fi
    "$VENV_DIR/bin/python3" -m pip install --quiet -r "$REQ_FILE"
    printf '%s\n' "$VENV_DIR/bin/python3"
}

DOCS_PY=$(resolve_docs_python)

if [ ! -d "$REPO_ROOT/docs/node_modules" ]; then
    if ! command -v npm >/dev/null 2>&1; then
        echo "Error: Node.js / npm is required to build docs." >&2
        exit 1
    fi
    echo "Installing documentation Node dependencies in docs/node_modules/..." >&2
    if [ -f "$REPO_ROOT/docs/package-lock.json" ]; then
        npm --prefix docs ci --no-audit --no-fund
    else
        npm --prefix docs install --no-audit --no-fund
    fi
fi

"$DOCS_PY" scripts/prepare_docs_assets.py
rm -rf docs/.astro/data-store.json
ASTRO_TELEMETRY_DISABLED=1 npm --prefix docs run build

echo "Built Astro Starlight + Lucode documentation site in build/docs/index.html"

if [ "${1:-}" = "--serve" ]; then
    PORT="${DOCS_PORT:-4321}"
    echo "Serving at http://127.0.0.1:${PORT}/"
    exec "$DOCS_PY" -m http.server "$PORT" --bind 127.0.0.1 --directory build/docs
fi
