# Аналитические запросы
-- ============================================================================
-- АНАЛИТИЧЕСКИЕ SQL-ЗАПРОСЫ ДЛЯ ДАТАСЕТА IMF FSI
-- Схема: fsi (таблицы: observation, series, country, sector, indicator, frequency, unit, dataset_meta)
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Запрос с CTE и JOIN
-- Цель: Вывести ТОП-5 секторов экономики по рентабельности (Net Income) 
-- за последний доступный год с указанием общего объема кредитования.
-- (Адаптация задачи "ТОП-5 заемщиков по чистой прибыли и непогашенным кредитам")
-- ----------------------------------------------------------------------------
WITH latest_year AS (
    -- Определяем максимальный доступный год в наборе данных
    SELECT MAX(EXTRACT(YEAR FROM period_start)) AS max_year
    FROM observation o
    JOIN series s ON o.series_id = s.series_id
),
profitability AS (
    -- Извлекаем данные по рентабельности за последний год
    SELECT 
        s.country_id,
        s.sector_id,
        c.country_name,
        sec.sector_name,
        o.obs_value AS net_income_ratio
    FROM observation o
    JOIN series s ON o.series_id = s.series_id
    JOIN country c ON s.country_id = c.country_id
    JOIN sector sec ON s.sector_id = sec.sector_id
    JOIN indicator i ON s.indicator_id = i.indicator_id
    JOIN latest_year ly ON EXTRACT(YEAR FROM o.period_start) = ly.max_year
    WHERE i.indicator_name ILIKE '%Net Income to Total Assets%' -- Показатель рентабельности активов
),
loan_volume AS (
    -- Агрегируем объем кредитов за тот же период
    SELECT 
        s.country_id,
        s.sector_id,
        SUM(o.obs_value) AS total_loans_volume
    FROM observation o
    JOIN series s ON o.series_id = s.series_id
    JOIN indicator i ON s.indicator_id = i.indicator_id
    JOIN latest_year ly ON EXTRACT(YEAR FROM o.period_start) = ly.max_year
    WHERE i.indicator_name ILIKE '%Total Loans%'
    GROUP BY s.country_id, s.sector_id
)
SELECT 
    p.country_name,
    p.sector_name,
    ROUND(p.net_income_ratio::numeric, 2) AS net_income_ratio_pct,
    ROUND(lv.total_loans_volume::numeric, 2) AS total_loans_volume
FROM profitability p
JOIN loan_volume lv 
  ON p.country_id = lv.country_id AND p.sector_id = lv.sector_id
ORDER BY p.net_income_ratio DESC
LIMIT 5;


-- ----------------------------------------------------------------------------
-- 2. Запрос с оконными функциями
-- Цель: Найти страны и сектора, где доля проблемных кредитов (NPL) превышает 20% 
-- от общих кредитов. 
-- (Адаптация задачи "обеспечение < 80% от суммы кредита" – индикатор высокого риска)
-- ----------------------------------------------------------------------------
WITH loan_metrics AS (
    SELECT 
        c.country_name,
        sec.sector_name,
        EXTRACT(YEAR FROM o.period_start) AS report_year,
        -- Оконная функция для расчета суммы по сектору и году без GROUP BY
        SUM(CASE WHEN i.indicator_name ILIKE '%Total Loans%' THEN o.obs_value ELSE 0 END) 
            OVER (PARTITION BY s.country_id, s.sector_id, EXTRACT(YEAR FROM o.period_start)) AS total_loans,
        SUM(CASE WHEN i.indicator_name ILIKE '%Non-performing Loans%' THEN o.obs_value ELSE 0 END) 
            OVER (PARTITION BY s.country_id, s.sector_id, EXTRACT(YEAR FROM o.period_start)) AS npl_loans
    FROM observation o
    JOIN series s ON o.series_id = s.series_id
    JOIN country c ON s.country_id = c.country_id
    JOIN sector sec ON s.sector_id = sec.sector_id
    JOIN indicator i ON s.indicator_id = i.indicator_id
    WHERE i.indicator_name ILIKE '%Loans%'
)
SELECT DISTINCT
    country_name,
    sector_name,
    report_year,
    ROUND((npl_loans / NULLIF(total_loans, 0) * 100)::numeric, 2) AS npl_ratio_pct
FROM loan_metrics
WHERE (npl_loans / NULLIF(total_loans, 0)) > 0.20 -- Порог риска > 20%
ORDER BY report_year DESC, npl_ratio_pct DESC;


-- ----------------------------------------------------------------------------
-- 3. Запрос с JOIN и GROUP BY (на выбор)
-- Цель: Рассчитать среднюю достаточность капитала (Capital to Assets) по секторам 
-- экономики в разрезе периодичности сбора данных (годовая, квартальная) за последние 5 лет.
-- ----------------------------------------------------------------------------
SELECT 
    sec.sector_name,
    f.freq_name,
    ROUND(AVG(o.obs_value)::numeric, 2) AS avg_capital_adequacy_pct,
    COUNT(DISTINCT s.series_id) AS active_series_count
FROM observation o
JOIN series s ON o.series_id = s.series_id
JOIN sector sec ON s.sector_id = sec.sector_id
JOIN frequency f ON s.freq_code = f.freq_code
JOIN indicator i ON s.indicator_id = i.indicator_id
WHERE i.indicator_name ILIKE '%Capital to Assets%'
  AND o.period_start >= CURRENT_DATE - INTERVAL '5 years'
GROUP BY sec.sector_name, f.freq_name
ORDER BY sec.sector_name, f.freq_name;


-- ----------------------------------------------------------------------------
-- 4. Создание и работа с материализованным представлением (MATERIALIZED VIEW)
-- Цель: Создать витрину данных для дашборда финансовой устойчивости, объединяющую 
-- последние доступные данные по капиталу, проблемным кредитам и ликвидности 
-- с автоматической оценкой уровня риска.
-- (Адаптация задачи "витрина по заемщикам, фин. показателям и кредитной нагрузке")
-- ----------------------------------------------------------------------------
CREATE MATERIALIZED VIEW mv_financial_stability_dashboard AS
WITH latest_dates AS (
    -- Находим самую свежую дату наблюдения для каждой комбинации страна-сектор-показатель
    SELECT 
        s.country_id,
        s.sector_id,
        s.indicator_id,
        MAX(o.period_start) AS max_date
    FROM observation o
    JOIN series s ON o.series_id = s.series_id
    GROUP BY s.country_id, s.sector_id, s.indicator_id
),
latest_values AS (
    -- Извлекаем сами значения за эти даты
    SELECT 
        ld.country_id,
        ld.sector_id,
        i.indicator_name,
        o.obs_value
    FROM latest_dates ld
    JOIN observation o ON o.period_start = ld.max_date
    JOIN series s ON o.series_id = s.series_id 
                 AND s.country_id = ld.country_id 
                 AND s.sector_id = ld.sector_id 
                 AND s.indicator_id = ld.indicator_id
    JOIN indicator i ON s.indicator_id = i.indicator_id
)
SELECT 
    c.country_name,
    sec.sector_name,
    MAX(CASE WHEN lv.indicator_name ILIKE '%Capital to Assets%' THEN lv.obs_value END) AS capital_adequacy_pct,
    MAX(CASE WHEN lv.indicator_name ILIKE '%Non-performing Loans%' THEN lv.obs_value END) AS npl_ratio_pct,
    MAX(CASE WHEN lv.indicator_name ILIKE '%Liquid Assets%' THEN lv.obs_value END) AS liquidity_ratio_pct,
    -- Бизнес-логика оценки риска на основе доли проблемных кредитов
    CASE 
        WHEN MAX(CASE WHEN lv.indicator_name ILIKE '%Non-performing Loans%' THEN lv.obs_value END) > 10 THEN 'Высокий риск'
        WHEN MAX(CASE WHEN lv.indicator_name ILIKE '%Non-performing Loans%' THEN lv.obs_value END) > 5 THEN 'Средний риск'
        ELSE 'Низкий риск'
    END AS risk_level
FROM latest_values lv
JOIN country c ON lv.country_id = c.country_id
JOIN sector sec ON lv.sector_id = sec.sector_id
GROUP BY c.country_name, sec.sector_name;

-- Команда для актуализации данных в витрине (выполняется по расписанию или после ETL):
-- REFRESH MATERIALIZED VIEW mv_financial_stability_dashboard;


-- ----------------------------------------------------------------------------
-- 5. Запрос с оконной функцией LAG (временные ряды)
-- Цель: Расчет годовой динамики (Year-over-Year, YoY) общих активов банковского сектора.
-- Позволяет аналитикам отслеживать темпы роста или сжатия финансового сектора.
-- ----------------------------------------------------------------------------
SELECT 
    c.country_name,
    EXTRACT(YEAR FROM o.period_start) AS report_year,
    o.obs_value AS current_assets,
    LAG(o.obs_value) OVER (PARTITION BY s.series_id ORDER BY o.period_start) AS prev_year_assets,
    ROUND(
        ((o.obs_value - LAG(o.obs_value) OVER (PARTITION BY s.series_id ORDER BY o.period_start)) 
        / NULLIF(LAG(o.obs_value) OVER (PARTITION BY s.series_id ORDER BY o.period_start), 0) * 100)::numeric, 2
    ) AS yoy_growth_pct
FROM observation o
JOIN series s ON o.series_id = s.series_id
JOIN country c ON s.country_id = c.country_id
JOIN sector sec ON s.sector_id = sec.sector_id
JOIN indicator i ON s.indicator_id = i.indicator_id
JOIN frequency f ON s.freq_code = f.freq_code
WHERE sec.sector_name ILIKE '%Deposit takers%' -- Банковский сектор
  AND i.indicator_name ILIKE '%Total Assets%'
  AND f.freq_code = 'A' -- Только годовые ('Annual') данные для корректного YoY
ORDER BY c.country_name, report_year;


-- ----------------------------------------------------------------------------
-- 6. Запрос на поиск аномалий (Data Quality)
-- Цель: Выявление статистических выбросов в данных (согласно T0 из Etap1.md: 
-- "Выбросы в Percent. Максимум 1.9e8 при типичных значениях меньше 1").
-- Находим наблюдения, отклоняющиеся более чем на 3 стандартных отклонения от среднего.
-- ----------------------------------------------------------------------------
WITH stats AS (
    -- Расчет среднего и стандартного отклонения по каждому показателю в разрезе сектора
    SELECT 
        s.indicator_id,
        s.sector_id,
        AVG(o.obs_value) AS mean_val,
        STDDEV(o.obs_value) AS stddev_val
    FROM observation o
    JOIN series s ON o.series_id = s.series_id
    GROUP BY s.indicator_id, s.sector_id
)
SELECT 
    c.country_name,
    sec.sector_name,
    i.indicator_name,
    o.period_start,
    o.obs_value AS anomalous_value,
    ROUND(st.mean_val::numeric, 2) AS sector_mean,
    ROUND(st.stddev_val::numeric, 2) AS sector_stddev
FROM observation o
JOIN series s ON o.series_id = s.series_id
JOIN country c ON s.country_id = c.country_id
JOIN sector sec ON s.sector_id = sec.sector_id
JOIN indicator i ON s.indicator_id = i.indicator_id
JOIN stats st ON s.indicator_id = st.indicator_id AND s.sector_id = st.sector_id
WHERE ABS(o.obs_value - st.mean_val) > (3 * st.stddev_val)
  AND st.stddev_val > 0 -- Исключаем случаи, где все значения одинаковы
ORDER BY ABS(o.obs_value - st.mean_val) DESC
LIMIT 20;
