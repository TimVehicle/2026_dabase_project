#!/usr/bin/env bash
# Использование: ./init.sh            - поднять БД и применить скрипты
#                ./init.sh --reset    - сначала удалить контейнер и данные (чистый запуск)
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
SQL_DIR="$PROJECT_DIR/sql"
COMPOSE=(docker compose -f "$PROJECT_DIR/docker-compose.yml")
PSQL=(psql -v ON_ERROR_STOP=1 -U postgres -d project_db)

# Порядок важен:
#   schema.sql             - таблицы, индексы, представление, audit.audit_log
#   triggers_functions.sql - функции, триггеры, расширение pg_stat_statements
#   queries.sql            - запросы и материализованная витрина
#   roles.sql              - ПОСЛЕДНИМ: выдаёт права на представление и витрину
SQL_FILES=(
  "schema.sql"
  "triggers_functions.sql"
  "queries.sql"
  "roles.sql"
)

if [[ "${1:-}" == "--reset" ]]; then
  echo "=== 0. Сбрасываем контейнер и данные ==="
  "${COMPOSE[@]}" down -v
fi

echo "=== 1. Запускаем Docker ==="
"${COMPOSE[@]}" up -d db

echo "=== 2. Ждём готовности БД ==="
# -h 127.0.0.1: при первом старте образ временно поднимает сервер только на сокете,
# проверка по TCP дожидается настоящего запуска
until "${COMPOSE[@]}" exec -T db \
      pg_isready -h 127.0.0.1 -U postgres -d project_db > /dev/null 2>&1; do
  echo "   ...ожидание БД..."
  sleep 2
done
echo "   БД готова!"

# Повторный запуск без сброса упал бы на CREATE TABLE / CREATE ROLE
if [[ -n "$("${COMPOSE[@]}" exec -T db "${PSQL[@]}" -tAc "SELECT to_regclass('public.dataset_meta')")" ]]; then
  echo "   ✘  Схема уже создана. Для чистого запуска: ./init.sh --reset"
  exit 1
fi

echo "=== 3. Выполняем SQL файлы ==="
for file in "${SQL_FILES[@]}"; do
  full_path="$SQL_DIR/$file"
  if [[ ! -f "$full_path" ]]; then
    echo "   ✘  $file — не найден"
    exit 1
  fi
  echo "   ▶  $file"
  if ! "${COMPOSE[@]}" exec -T db "${PSQL[@]}" < "$full_path"; then
    echo "   ✘  Ошибка в $file"
    exit 1
  fi
done

echo "=== 4. Запускаем Jupyter ==="
"${COMPOSE[@]}" up -d --build jupyter
echo "   Jupyter: http://localhost:8888 (пароль: student)"

echo "=== Готово! ==="
