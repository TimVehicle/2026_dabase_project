-- DCL-скрипты (роли, GRANT/REVOKE)

-- ----------------------------------------------------------------------------
-- 1. СОЗДАНИЕ РОЛЕЙ
-- ----------------------------------------------------------------------------
-- Создаём роли с возможностью логина (в продакшене пароли задаются отдельно)
CREATE ROLE fsi_analyst   LOGIN PASSWORD 'analyst_secure_pass';
CREATE ROLE fsi_supervisor LOGIN PASSWORD 'supervisor_secure_pass';
CREATE ROLE fsi_loader    LOGIN PASSWORD 'loader_secure_pass';
CREATE ROLE fsi_dba       LOGIN PASSWORD 'dba_secure_pass';

-- ----------------------------------------------------------------------------
-- 2. ПРАВА НА УРОВНЕ СХЕМЫ
-- ----------------------------------------------------------------------------
-- Всем ролям нужен USAGE на схему, чтобы видеть объекты внутри неё
GRANT USAGE ON SCHEMA fsi TO fsi_analyst, fsi_supervisor, fsi_loader, fsi_dba;

-- Администратор БД получает полный контроль над схемой (создание таблиц, индексов)
GRANT CREATE ON SCHEMA fsi TO fsi_dba;

-- ----------------------------------------------------------------------------
-- 3. ПРАВА НА ТАБЛИЦЫ (согласно Матрице доступа)
-- ----------------------------------------------------------------------------

-- 3.1. Аналитик данных (fsi_analyst) — ТОЛЬКО ЧТЕНИЕ открытых данных
GRANT SELECT ON TABLE 
    fsi.dataset_meta, 
    fsi.country, fsi.sector, fsi.unit, fsi.frequency, 
    fsi.indicator, fsi.series, fsi.observation 
TO fsi_analyst;

-- 3.2. Сотрудник органа надзора (fsi_supervisor) — ТОЛЬКО ЧТЕНИЕ открытых данных
GRANT SELECT ON TABLE 
    fsi.dataset_meta, 
    fsi.country, fsi.sector, fsi.unit, fsi.frequency, 
    fsi.indicator, fsi.series, fsi.observation 
TO fsi_supervisor;

-- 3.3. Оператор загрузки данных (fsi_loader) — ЗАПИСЬ без удаления истории
-- Справочники и метаданные: чтение, добавление, обновление
GRANT SELECT, INSERT, UPDATE ON TABLE 
    fsi.dataset_meta, 
    fsi.country, fsi.sector, fsi.unit, fsi.frequency, 
    fsi.indicator, fsi.series 
TO fsi_loader;

-- Наблюдения: только чтение и добавление (UPDATE/DELETE запрещены бизнес-правилом)
GRANT SELECT, INSERT ON TABLE fsi.observation TO fsi_loader;

-- Таблицы аудита: чтение (с ограничением RLS, см. ниже)
GRANT SELECT ON TABLE fsi.audit_log TO fsi_loader;

-- 3.4. Администратор БД (fsi_dba) — ПОЛНЫЙ ДОСТУП
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA fsi TO fsi_dba;

-- ----------------------------------------------------------------------------
-- 4. ПРАВА НА ПОСЛЕДОВАТЕЛЬНОСТИ (для работы с IDENTITY-колонками)
-- ----------------------------------------------------------------------------
-- Оператору нужны права на последовательности для генерации PK при INSERT
GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA fsi TO fsi_loader;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA fsi TO fsi_dba;

-- ----------------------------------------------------------------------------
-- 5. ЗАЩИТА КОММЕРЧЕСКОЙ ТАЙНЫ (Row-Level Security для audit_log)
-- ----------------------------------------------------------------------------
-- Включаем RLS для таблицы аудита
ALTER TABLE fsi.audit_log ENABLE ROW LEVEL SECURITY;

-- Политика: оператор загрузки видит ТОЛЬКО записи, где performed_by = его логин
CREATE POLICY loader_own_logs ON fsi.audit_log
    FOR SELECT
    TO fsi_loader
    USING (performed_by = current_user);

-- Политика: администратор БД видит всё
CREATE POLICY dba_all_logs ON fsi.audit_log
    FOR SELECT
    TO fsi_dba
    USING (true);

-- Аналитик и сотрудник надзора не имеют прав SELECT на audit_log вообще,
-- поэтому политики для них не нужны (доступ закрыт на уровне GRANT).
