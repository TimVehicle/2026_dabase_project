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
GRANT USAGE ON SCHEMA public TO fsi_analyst, fsi_supervisor, fsi_loader, fsi_dba;

-- Администратор БД получает полный контроль над схемой (создание таблиц, индексов)
GRANT CREATE ON SCHEMA public TO fsi_dba;

-- Схема аудита: видят её только loader и dba
GRANT USAGE ON SCHEMA audit TO fsi_loader, fsi_dba;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA audit TO fsi_dba;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA audit TO fsi_dba;

-- ----------------------------------------------------------------------------
-- 3. ПРАВА НА ТАБЛИЦЫ (согласно Матрице доступа)
-- ----------------------------------------------------------------------------

-- 3.1. Аналитик данных (fsi_analyst) — ТОЛЬКО ЧТЕНИЕ открытых данных
GRANT SELECT ON TABLE 
    public.dataset_meta, 
    public.country, public.sector, public.unit, public.frequency, 
    public.indicator, public.series, public.observation, public.series_observation 
TO fsi_analyst;

-- 3.2. Сотрудник органа надзора (fsi_supervisor) — ТОЛЬКО ЧТЕНИЕ открытых данных
GRANT SELECT ON TABLE 
    public.dataset_meta, 
    public.country, public.sector, public.unit, public.frequency, 
    public.indicator, public.series, public.observation, public.series_observation 
TO fsi_supervisor;

-- 3.3. Оператор загрузки данных (fsi_loader) — ЗАПИСЬ без удаления истории
-- Справочники и метаданные: чтение, добавление, обновление
GRANT SELECT, INSERT, UPDATE ON TABLE 
    public.dataset_meta, 
    public.country, public.sector, public.unit, public.frequency, 
    public.indicator, public.series 
TO fsi_loader;

-- Наблюдения и их связи с рядами: только чтение и добавление (UPDATE/DELETE запрещены бизнес-правилом)
GRANT SELECT, INSERT ON TABLE public.observation, public.series_observation TO fsi_loader;

-- Таблицы аудита: чтение (с ограничением RLS, см. ниже)
GRANT SELECT ON TABLE audit.audit_log TO fsi_loader;

-- 3.4. Администратор БД (fsi_dba) — ПОЛНЫЙ ДОСТУП
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO fsi_dba;

-- 3.5. Представление и материализованная витрина (открытые данные, только чтение).
-- Объекты создаются в schema.sql (v_observation_flat) и queries.sql (витрина),
-- поэтому roles.sql выполняется ПОСЛЕДНИМ.
GRANT SELECT ON public.v_observation_flat, public.mv_financial_stability_dashboard
TO fsi_analyst, fsi_supervisor;

-- ----------------------------------------------------------------------------
-- 4. ПРАВА НА ПОСЛЕДОВАТЕЛЬНОСТИ (для работы с IDENTITY-колонками)
-- ----------------------------------------------------------------------------
-- Оператору нужны права на последовательности для генерации PK при INSERT
GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA public TO fsi_loader;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO fsi_dba;

-- ----------------------------------------------------------------------------
-- 5. ЗАЩИТА КОММЕРЧЕСКОЙ ТАЙНЫ (Row-Level Security для audit_log)
-- ----------------------------------------------------------------------------
-- Включаем RLS для таблицы аудита
ALTER TABLE audit.audit_log ENABLE ROW LEVEL SECURITY;

-- Политика: оператор загрузки видит ТОЛЬКО записи, где performed_by = его логин
CREATE POLICY loader_own_logs ON audit.audit_log
    FOR SELECT
    TO fsi_loader
    USING (performed_by = current_user);

-- Политика: администратор БД видит и изменяет все записи журнала
-- (ротация журналов; без FOR ALL при включённой RLS DBA не смог бы писать и удалять)
CREATE POLICY dba_all_logs ON audit.audit_log
    FOR ALL
    TO fsi_dba
    USING (true)
    WITH CHECK (true);

-- Аналитик и сотрудник надзора не имеют прав SELECT на audit_log вообще,
-- поэтому политики для них не нужны (доступ закрыт на уровне GRANT).
