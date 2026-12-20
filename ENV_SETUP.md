# Окружение проекта (Docker + JupyterLab + PostgreSQL)

## Запуск

```bash
cp .env.example .env
```
необязательно, есть значения по умолчанию
```bash
./init.sh --reset
```
БД: схема, функции, витрина, роли (первый раз соберётся образ Jupyter)

- JupyterLab: http://localhost:8888 (пароль `student`), проверка -> [notebooks/00_check_connection.ipynb](notebooks/00_check_connection.ipynb)
- PostgreSQL: `localhost:5432`, база `project_db`, `postgres` / `postgres`

## Команды

```bash
docker compose ps                         # состояние
docker compose logs -f jupyter            # логи Jupyter
docker compose stop / start               # остановить / запустить (данные сохраняются)
docker compose up -d --build jupyter      # пересобрать образ после правки requirements.txt
docker compose down -v                    # удалить контейнеры И данные БД
docker exec -it dbase_project_db psql -U postgres -d project_db
```

## Структура

- `docker-compose.yml` — сервисы `db` и `jupyter`
- `docker/jupyter/` — Dockerfile и entrypoint Jupyter
- `python/requirements.txt` — зависимости (одни и те же для Docker и локального запуска)
- `notebooks/` — ноутбуки
- `data/` — исходные CSV (в git не попадают, кроме `codes_dictionary.csv`)
