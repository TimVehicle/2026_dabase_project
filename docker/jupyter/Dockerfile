# Контекст сборки - корень репозитория (см. docker-compose.yml)
FROM python:3.11-slim-bookworm

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    LANG=C.UTF-8

# psql / pg_dump внутри контейнера (удобно для проверок из терминала Jupyter)
RUN apt-get update && apt-get install -y --no-install-recommends \
        postgresql-client curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Python-пакеты: один requirements.txt на весь проект
COPY python/requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt

RUN useradd -m -s /bin/bash student \
    && mkdir -p /home/student/work \
    && chown -R student:student /home/student

COPY docker/jupyter/entrypoint.sh /usr/local/bin/entrypoint.sh
# sed убирает \r, если файл был сохранён с окончаниями строк Windows
RUN sed -i 's/\r$//' /usr/local/bin/entrypoint.sh && chmod +x /usr/local/bin/entrypoint.sh

ENV JUPYTER_PASSWORD=student \
    JUPYTER_PORT=8888

USER student
WORKDIR /home/student/work
EXPOSE 8888
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
