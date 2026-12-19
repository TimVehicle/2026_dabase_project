-- Функции, процедуры, триггеры

-- 1. Функция PL/pgSQL: Оценка уровня риска сектора
-- Вместо "заемщика" функция оценивает риск конкретного сектора экономики в стране за указанный год. Риск рассчитывается как доля проблемных кредитов (NPL) в общих кредитах (аналог "долга к выручке" на макроуровне).

CREATE OR REPLACE FUNCTION calculate_sector_risk(
    p_country_id INT,
    p_sector_id INT,
    p_year INT
)
RETURNS VARCHAR(10)
LANGUAGE plpgsql
AS $$
DECLARE
    v_npl_value NUMERIC;
    v_total_loans NUMERIC;
    v_risk_ratio NUMERIC;
BEGIN
    -- Получаем объем проблемных кредитов (Non-performing loans)
    SELECT o.obs_value INTO v_npl_value
    FROM observation o
    JOIN series_observation so ON so.observation_id = o.observation_id
    JOIN series s ON s.series_id = so.series_id
    JOIN indicator i ON s.indicator_id = i.indicator_id
    WHERE s.country_id = p_country_id 
      AND s.sector_id = p_sector_id
      AND EXTRACT(YEAR FROM o.period_start) = p_year
      AND i.indicator_name ILIKE '%Non-performing loans%';

    -- Получаем объем общих кредитов (Total loans)
    SELECT o.obs_value INTO v_total_loans
    FROM observation o
    JOIN series_observation so ON so.observation_id = o.observation_id
    JOIN series s ON s.series_id = so.series_id
    JOIN indicator i ON s.indicator_id = i.indicator_id
    WHERE s.country_id = p_country_id 
      AND s.sector_id = p_sector_id
      AND EXTRACT(YEAR FROM o.period_start) = p_year
      AND i.indicator_name ILIKE '%Total loans%';

    -- Если данных нет, возвращаем UNKNOWN
    IF v_npl_value IS NULL OR v_total_loans IS NULL OR v_total_loans = 0 THEN
        RETURN 'UNKNOWN';
    END IF;

    -- Расчет соотношения (аналог "долг к выручке")
    v_risk_ratio := (v_npl_value / v_total_loans) * 100;

    -- Определение уровня риска
    IF v_risk_ratio > 10.0 THEN
        RETURN 'HIGH';
    ELSIF v_risk_ratio > 5.0 THEN
        RETURN 'MEDIUM';
    ELSE
        RETURN 'LOW';
    END IF;
END;
$$;

-- 2. Триггер BEFORE INSERT OR UPDATE: Проверка бизнес-правил (Data Quality)
-- Наблюдение больше не хранит series_id, поэтому показатель известен только
-- в момент привязки наблюдения к ряду. Проверка вешается на series_observation.

-- 1. Функция триггера
CREATE OR REPLACE FUNCTION check_observation_quality()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_indicator_name VARCHAR;
    v_value          NUMERIC;
BEGIN
    SELECT i.indicator_name INTO v_indicator_name
    FROM indicator i
    JOIN series s ON i.indicator_id = s.indicator_id
    WHERE s.series_id = NEW.series_id;

    SELECT o.obs_value INTO v_value
    FROM observation o
    WHERE o.observation_id = NEW.observation_id;

    -- Бизнес-правило: процентный показатель-отношение не может быть < 0 или > 100.
    -- Это отсекает аномалии типа "1.9e8", упомянутые в замечаниях к T0.
    IF v_indicator_name ILIKE '%Percent%' AND v_indicator_name ILIKE '%Ratio%' THEN
        IF v_value < 0 OR v_value > 100 THEN
            RAISE EXCEPTION 'Ошибка бизнес-правила (Data Quality): Значение процентного показателя (%%) должно быть в диапазоне 0-100. Получено: %. Показатель: %',
                v_value, v_indicator_name;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

-- 2. Привязка триггера к таблице series_observation
-- (observation и link нужно вставлять в одной транзакции: при ошибке откатится всё)
CREATE TRIGGER trg_check_observation_quality
BEFORE INSERT OR UPDATE ON series_observation
FOR EACH ROW
EXECUTE FUNCTION check_observation_quality();

-- Обоснование: Гарантирует целостность данных на уровне БД. Согласно матрице доступа, fsi_loader может делать INSERT в observation и series_observation, но не должен иметь возможности загрузить экономически невозможные значения, которые пройдут синтаксическую проверку типа NUMERIC(26,10), но нарушат логику.

-- 3. Триггер аудита для таблиц коммерческой тайны

-- 1. Таблица аудита audit.audit_log создаётся в schema.sql

-- 2. Универсальная функция аудита
-- SECURITY DEFINER: loader не имеет INSERT на audit_log, запись делает функция.
-- Автор изменения берётся из SESSION_USER (DEFAULT колонки), а не CURRENT_USER.
CREATE OR REPLACE FUNCTION audit.log_audit_changes()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, audit
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO audit.audit_log (table_name, operation, new_data)
        VALUES (TG_TABLE_NAME, TG_OP, row_to_json(NEW)::jsonb);
        RETURN NEW;
        
    ELSIF TG_OP = 'UPDATE' THEN
        INSERT INTO audit.audit_log (table_name, operation, old_data, new_data)
        VALUES (TG_TABLE_NAME, TG_OP, row_to_json(OLD)::jsonb, row_to_json(NEW)::jsonb);
        RETURN NEW;
        
    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO audit.audit_log (table_name, operation, old_data)
        VALUES (TG_TABLE_NAME, TG_OP, row_to_json(OLD)::jsonb);
        RETURN OLD;
    END IF;
    
    RETURN NULL;
END;
$$;

-- 3. Привязка триггера к таблице dataset_meta
CREATE TRIGGER trg_audit_dataset_meta
AFTER INSERT OR UPDATE OR DELETE ON public.dataset_meta
FOR EACH ROW
EXECUTE FUNCTION audit.log_audit_changes();

--Обоснование: Реализует принцип non-repudiation (неотказуемости), требуемый для коммерческой тайны. Любое изменение метаданных выгрузки (кто, когда, что было до и после) фиксируется в формате JSONB, что позволяет гибко анализировать изменения без изменения схемы таблицы audit_log. Согласно матрице, fsi_loader может читать только свои записи, а fsi_dba управляет таблицей.

-- Мониторинг и статистика использования таблиц
-- Для выполнения этих запросов необходимо включить стандартное расширение PostgreSQL, которое собирает статистику выполненных запросов.

-- Выполняется один раз от имени роли fsi_dba
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

-- Запрос А: Самые частые и ресурсоемкие запросы

SELECT 
    query AS "Текст запроса",
    calls AS "Кол-во выполнений",
    ROUND(total_exec_time::numeric, 2) AS "Общее время (мс)",
    ROUND(mean_exec_time::numeric, 2) AS "Среднее время (мс)",
    ROUND((total_exec_time / SUM(total_exec_time) OVER() * 100)::numeric, 2) AS "% от общего времени БД"
FROM pg_stat_statements
WHERE query ~* '(observation|series|country|sector|indicator|dataset_meta)' -- Фильтр по нашим таблицам
ORDER BY total_exec_time DESC
LIMIT 5;

--Пояснение: Использует представление pg_stat_statements. Показывает, какие именно аналитические запросы (например, из queries.sql с JOIN и оконными функциями) потребляют больше всего процессорного времени. Помогает выявить необходимость создания материализованных представлений (MATERIALIZED VIEW).

-- Запрос Б: Эффективность использования индексов

SELECT 
    pg_class.relname AS "Таблица",
    indexrelname AS "Индекс",
    idx_scan AS "Сканирований индекса",
    idx_tup_read AS "Прочитано кортежей через индекс",
    idx_tup_fetch AS "Получено строк через индекс",
    CASE 
        WHEN idx_scan = 0 THEN 'НЕ ИСПОЛЬЗУЕТСЯ'
        ELSE 'Активен'
    END AS "Статус"
FROM pg_stat_user_indexes
JOIN pg_index USING (indexrelid)
JOIN pg_class ON pg_class.oid = pg_index.indrelid
WHERE schemaname IN ('public', 'audit')
ORDER BY idx_scan DESC;

--Пояснение: Анализирует pg_stat_user_indexes. Лишние индексы замедляют INSERT для роли fsi_loader.

-- Запрос В: Использование дискового пространства и "раздувание" (Bloat)

SELECT 
    relname AS "Таблица",
    pg_size_pretty(pg_relation_size(relid)) AS "Размер данных",
    pg_size_pretty(pg_total_relation_size(relid) - pg_relation_size(relid)) AS "Размер индексов",
    pg_size_pretty(pg_total_relation_size(relid)) AS "Общий размер",
    n_live_tup AS "Живых строк",
    n_dead_tup AS "Мертвых строк (требуют VACUUM)",
    ROUND(100.0 * n_dead_tup / NULLIF(n_live_tup + n_dead_tup, 0), 2) AS "% мертвых строк"
FROM pg_stat_user_tables
WHERE schemaname IN ('public', 'audit')
ORDER BY pg_total_relation_size(relid) DESC;

--Пояснение: Использует pg_stat_user_tables и функции размера. Критически важен для таблицы observation. Хотя fsi_loader не может делать UPDATE/DELETE в observation (согласно матрице доступа), мертвые строки могут накапливаться при сбоях или административных операциях fsi_dba. Высокий процент "мертвых строк" указывает на необходимость запуска VACUUM. Также помогает планировать дисковую квоту для долгосрочного хранения данных с 1995 по 2100 год






