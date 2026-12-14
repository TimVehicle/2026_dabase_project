-- Функции, процедуры, триггеры

-- 1. Функция PL/pgSQL: Оценка уровня риска сектора
-- Вместо "заемщика" функция оценивает риск конкретного сектора экономики в стране за указанный год. Риск рассчитывается как доля проблемных кредитов (NPL) в общих кредитах (аналог "долга к выручке" на макроуровне).

CREATE OR REPLACE FUNCTION fsi.calculate_sector_risk(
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
    FROM fsi.observation o
    JOIN fsi.series s ON o.series_id = s.series_id
    JOIN fsi.indicator i ON s.indicator_id = i.indicator_id
    WHERE s.country_id = p_country_id 
      AND s.sector_id = p_sector_id
      AND EXTRACT(YEAR FROM o.period_start) = p_year
      AND i.indicator_name ILIKE '%Non-performing loans%';

    -- Получаем объем общих кредитов (Total loans)
    SELECT o.obs_value INTO v_total_loans
    FROM fsi.observation o
    JOIN fsi.series s ON o.series_id = s.series_id
    JOIN fsi.indicator i ON s.indicator_id = i.indicator_id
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
  
-- 1. Функция триггера
CREATE OR REPLACE FUNCTION fsi.check_observation_quality()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_indicator_name VARCHAR;
BEGIN
    -- Определяем имя показателя для проверяемой строки
    SELECT i.indicator_name INTO v_indicator_name
    FROM fsi.indicator i
    JOIN fsi.series s ON i.indicator_id = s.indicator_id
    WHERE s.series_id = NEW.series_id;

    -- Бизнес-правило: Если показатель измеряется в процентах и является отношением (Ratio),
    -- его значение не может быть отрицательным или превышать 100.
    -- Это отсекает аномалии типа "1.9e8", упомянутые в замечаниях к T0.
    IF v_indicator_name ILIKE '%Percent%' AND v_indicator_name ILIKE '%Ratio%' THEN
        IF NEW.obs_value < 0 OR NEW.obs_value > 100 THEN
            RAISE EXCEPTION 'Ошибка бизнес-правила (Data Quality): Значение процентного показателя (%%) должно быть в диапазоне 0-100. Получено: %. Показатель: %',
                NEW.obs_value, v_indicator_name;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

-- 2. Привязка триггера к таблице observation
CREATE TRIGGER trg_check_observation_quality
BEFORE INSERT OR UPDATE ON fsi.observation
FOR EACH ROW
EXECUTE FUNCTION fsi.check_observation_quality();

-- Обоснование: Гарантирует целостность данных на уровне БД. Согласно матрице доступа, fsi_loader может делать INSERT в observation, но не должен иметь возможности загрузить экономически невозможные значения, которые пройдут синтаксическую проверку типа NUMERIC(26,10), но нарушат логику.

-- 3. Триггер аудита для таблиц коммерческой тайны

-- 1. Создание таблицы аудита (инструмент внутренних пользователей)
CREATE TABLE IF NOT EXISTS fsi.audit_log (
    log_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    table_name VARCHAR(64) NOT NULL,
    operation VARCHAR(10) NOT NULL, -- INSERT, UPDATE, DELETE
    performed_by VARCHAR(64) DEFAULT CURRENT_USER,
    performed_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP,
    old_data JSONB,
    new_data JSONB
);

-- 2. Универсальная функция аудита
CREATE OR REPLACE FUNCTION fsi.log_audit_changes()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO fsi.audit_log (table_name, operation, new_data)
        VALUES (TG_TABLE_NAME, TG_OP, row_to_json(NEW)::jsonb);
        RETURN NEW;
        
    ELSIF TG_OP = 'UPDATE' THEN
        INSERT INTO fsi.audit_log (table_name, operation, old_data, new_data)
        VALUES (TG_TABLE_NAME, TG_OP, row_to_json(OLD)::jsonb, row_to_json(NEW)::jsonb);
        RETURN NEW;
        
    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO fsi.audit_log (table_name, operation, old_data)
        VALUES (TG_TABLE_NAME, TG_OP, row_to_json(OLD)::jsonb);
        RETURN OLD;
    END IF;
    
    RETURN NULL;
END;
$$;

-- 3. Привязка триггера к таблице dataset_meta
CREATE TRIGGER trg_audit_dataset_meta
AFTER INSERT OR UPDATE OR DELETE ON fsi.dataset_meta
FOR EACH ROW
EXECUTE FUNCTION fsi.log_audit_changes();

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
WHERE query LIKE '%fsi.%' -- Фильтр по нашей схеме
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
WHERE schemaname = 'fsi'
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
WHERE schemaname = 'fsi'
ORDER BY pg_total_relation_size(relid) DESC;

--Пояснение: Использует pg_stat_user_tables и функции размера. Критически важен для таблицы observation. Хотя fsi_loader не может делать UPDATE/DELETE в observation (согласно матрице доступа), мертвые строки могут накапливаться при сбоях или административных операциях fsi_dba. Высокий процент "мертвых строк" указывает на необходимость запуска VACUUM. Также помогает планировать дисковую квоту для долгосрочного хранения данных с 1995 по 2100 год






