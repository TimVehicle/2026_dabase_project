#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
SQL_DIR="$PROJECT_DIR/sql"

SQL_FILES=(
  "schema.sql"
  "triggers_functions.sql"
  "roles.sql"
)

echo "=== 1. Запускаем Docker ==="
docker compose -f "$PROJECT_DIR/docker-compose.yml" up -d

echo "=== 2. Ждём готовности БД ==="
until docker compose -f "$PROJECT_DIR/docker-compose.yml" exec -T db \
      pg_isready -U postgres -d project_db > /dev/null 2>&1; do
  echo "   ...ожидание БД..."
  sleep 2
done
echo "   БД готова!"

echo "=== 3. Выполняем SQL файлы ==="
for file in "${SQL_FILES[@]}"; do
  full_path="$SQL_DIR/$file"
  if [[ -f "$full_path" ]]; then
    echo "   ▶  $file"
    docker compose -f "$PROJECT_DIR/docker-compose.yml" exec -T db \
      psql -U postgres -d project_db < "$full_path"
    if [[ $? -ne 0 ]]; then
      echo "   ✘  Ошибка в $file"
      exit 1
    fi
  else
    echo "   ✘  $file — не найден"
    exit 1
  fi
done

echo "=== Готово! ==="