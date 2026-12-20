#!/bin/bash
set -euo pipefail

echo "=== Запуск JupyterLab на 0.0.0.0:${JUPYTER_PORT:-8888} ==="
echo "    БД: ${DB_USER:-postgres}@${DB_HOST:-db}:${DB_PORT:-5432}/${DB_NAME:-project_db}"

HASH="$(python -c "from jupyter_server.auth import passwd; print(passwd('${JUPYTER_PASSWORD:-student}'))")"

exec jupyter lab \
    --ip=0.0.0.0 \
    --port="${JUPYTER_PORT:-8888}" \
    --no-browser \
    --ServerApp.password="$HASH" \
    --ServerApp.password_required=True \
    --ServerApp.allow_remote_access=True \
    --ServerApp.base_url=/ \
    --notebook-dir=/home/student/work
