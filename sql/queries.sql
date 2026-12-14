-- ============================================================================
-- АНАЛИТИЧЕСКИЕ SQL-ЗАПРОСЫ ДЛЯ ДАТАСЕТА IMF FSI
-- Схема public. Запросы 1, 2, 4, 5, 6 читают плоское представление v_observation_flat
-- (см. schema.sql): оно уже содержит страну, сектор, показатель, единицу, частоту,
-- период и значение. Запрос 3 оставлен на базовых таблицах и показывает JOIN
-- и GROUP BY явно (требование методички).
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Запрос с CTE и JOIN
-- Цель: Вывести ТОП-5 секторов экономики по рентабельности (Net Income)
-- за последний доступный год с указанием общего объема кредитования.
-- (Адаптация задачи "ТОП-5 заемщиков по чистой прибыли и непогашенным кредитам")
-- Год отбирается диапазоном дат, а не EXTRACT(YEAR ...): так запрос может
-- использовать индекс idx_observation_period.
-- ----------------------------------------------------------------------------
WITH latest_year AS (
    -- Максимальный доступный год в наборе данных
    SELECT EXTRACT(YEAR FROM MAX(period_start))::int AS max_year
    FROM observation
),
profitability AS (
    -- Рентабельность активов за последний год
    SELECT
        v.country_name,
        v.sector_name,
        v.obs_value AS net_income_ratio
    FROM v_observation_flat v
    JOIN latest_year ly
      ON v.period_start >= make_date(ly.max_year, 1, 1)
     AND v.period_start <  make_date(ly.max_year + 1, 1, 1)
    WHERE v.indicator_name ILIKE '%Net Income to Total Assets%'
),
loan_volume AS (
    -- Объем кредитов за тот же период
    SELECT
        v.country_name,
        v.sector_name,
        SUM(v.obs_value) AS total_loans_volume
    FROM v_observation_flat v
    JOIN latest_year ly
      ON v.period_start >= make_date(ly.max_year, 1, 1)
     AND v.period_start <  make_date(ly.max_year + 1, 1, 1)
    WHERE v.indicator_name ILIKE '%Total Loans%'
    GROUP BY v.country_name, v.sector_name
)
SELECT
    p.country_name,
    p.sector_name,
    ROUND(p.net_income_ratio::numeric, 2) AS net_income_ratio_pct,
    ROUND(lv.total_loans_volume::numeric, 2) AS total_loans_volume
FROM profitability p
JOIN loan_volume lv
  ON p.country_name = lv.country_name AND p.sector_name = lv.sector_name
ORDER BY p.net_income_ratio DESC
LIMIT 5;


-- ----------------------------------------------------------------------------
-- 2. Запрос с оконными функциями
-- Цель: Найти страны и сектора, где доля проблемных кредитов (NPL) превышает 20%
-- от общих кредитов.
-- (Адаптация задачи "обеспечение < 80% от суммы кредита" - индикатор высокого риска)
-- ----------------------------------------------------------------------------
WITH loan_metrics AS (
    SELECT
        v.country_name,
        v.sector_name,
        EXTRACT(YEAR FROM v.period_start) AS report_year,
        -- Оконная функция: сумма по стране, сектору и году без GROUP BY
        SUM(CASE WHEN v.indicator_name ILIKE '%Total Loans%' THEN v.obs_value ELSE 0 END)
            OVER (PARTITION BY v.country_name, v.sector_name, EXTRACT(YEAR FROM v.period_start)) AS total_loans,
        SUM(CASE WHEN v.indicator_name ILIKE '%Non-performing Loans%' THEN v.obs_value ELSE 0 END)
            OVER (PARTITION BY v.country_name, v.sector_name, EXTRACT(YEAR FROM v.period_start)) AS npl_loans
    FROM v_observation_flat v
    WHERE v.indicator_name ILIKE '%Loans%'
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
-- Написан на базовых таблицах: связь рядов и наблюдений идет через series_observation.
-- ----------------------------------------------------------------------------
SELECT
    sec.sector_name,
    f.freq_name,
    ROUND(AVG(o.obs_value)::numeric, 2) AS avg_capital_adequacy_pct,
    COUNT(DISTINCT s.series_id) AS active_series_count
FROM observation o
JOIN series_observation so ON so.observation_id = o.observation_id
JOIN series s ON s.series_id = so.series_id
JOIN sector sec ON s.sector_id = sec.sector_id
JOIN frequency f ON s.freq_code = f.freq_code
JOIN indicator i ON s.indicator_id = i.indicator_id
WHERE i.indicator_name ILIKE '%Capital to Assets%'
  AND o.period_start >= CURRENT_DATE - INTERVAL '5 years'
GROUP BY sec.sector_name, f.freq_name
ORDER BY sec.sector_name, f.freq_name;


-- ----------------------------------------------------------------------------
-- 4. Создание и работа с материализованным представлением (MATERIALIZED VIEW)
-- Цель: Витрина данных для дашборда финансовой устойчивости: последние доступные
-- значения капитала, проблемных кредитов и ликвидности по стране и сектору
-- с автоматической оценкой уровня риска.
-- (Адаптация задачи "витрина по заемщикам, фин. показателям и кредитной нагрузке")
-- ----------------------------------------------------------------------------
CREATE MATERIALIZED VIEW mv_financial_stability_dashboard AS
WITH latest_values AS (
    -- Для каждой комбинации страна-сектор-показатель берем самое свежее наблюдение
    SELECT DISTINCT ON (v.country_name, v.sector_name, v.indicator_name)
        v.country_name,
        v.sector_name,
        v.indicator_name,
        v.obs_value
    FROM v_observation_flat v
    ORDER BY v.country_name, v.sector_name, v.indicator_name,
             v.period_start DESC, v.series_id
)
SELECT
    lv.country_name,
    lv.sector_name,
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
GROUP BY lv.country_name, lv.sector_name;

-- Уникальный индекс витрины: нужен для REFRESH ... CONCURRENTLY и точечных выборок
CREATE UNIQUE INDEX uq_mv_fsd_country_sector
    ON mv_financial_stability_dashboard (country_name, sector_name);

-- Обновление витрины (по расписанию или после загрузки данных):
REFRESH MATERIALIZED VIEW mv_financial_stability_dashboard;
-- Без блокировки чтения (после первого наполнения):
-- REFRESH MATERIALIZED VIEW CONCURRENTLY mv_financial_stability_dashboard;


-- ----------------------------------------------------------------------------
-- 5. Запрос с оконной функцией LAG (временные ряды)
-- Цель: Годовая динамика (Year-over-Year, YoY) общих активов банковского сектора.
-- Позволяет отслеживать темпы роста или сжатия финансового сектора.
-- ----------------------------------------------------------------------------
SELECT
    v.country_name,
    EXTRACT(YEAR FROM v.period_start) AS report_year,
    v.obs_value AS current_assets,
    LAG(v.obs_value) OVER w AS prev_year_assets,
    ROUND(
        ((v.obs_value - LAG(v.obs_value) OVER w)
        / NULLIF(LAG(v.obs_value) OVER w, 0) * 100)::numeric, 2
    ) AS yoy_growth_pct
FROM v_observation_flat v
WHERE v.sector_name ILIKE '%Deposit takers%' -- Банковский сектор
  AND v.indicator_name ILIKE '%Total Assets%'
  AND v.freq_name = 'Annual' -- Только годовые данные для корректного YoY
WINDOW w AS (PARTITION BY v.series_id ORDER BY v.period_start)
ORDER BY v.country_name, report_year;


-- ----------------------------------------------------------------------------
-- 6. Запрос на поиск аномалий (Data Quality)
-- Цель: Выявление статистических выбросов в данных (известны выбросы в Percent:
-- максимум 1.9e8 при типичных значениях меньше 1).
-- Находим наблюдения, отклоняющиеся более чем на 3 стандартных отклонения от среднего.
-- ----------------------------------------------------------------------------
WITH stats AS (
    -- Среднее и стандартное отклонение по каждому показателю в разрезе сектора
    SELECT
        v.sector_name,
        v.indicator_name,
        AVG(v.obs_value) AS mean_val,
        STDDEV(v.obs_value) AS stddev_val
    FROM v_observation_flat v
    GROUP BY v.sector_name, v.indicator_name
)
SELECT
    v.country_name,
    v.sector_name,
    v.indicator_name,
    v.period_start,
    v.obs_value AS anomalous_value,
    ROUND(st.mean_val::numeric, 2) AS sector_mean,
    ROUND(st.stddev_val::numeric, 2) AS sector_stddev
FROM v_observation_flat v
JOIN stats st ON st.sector_name = v.sector_name AND st.indicator_name = v.indicator_name
WHERE ABS(v.obs_value - st.mean_val) > (3 * st.stddev_val)
  AND st.stddev_val > 0 -- Исключаем случаи, где все значения одинаковы
ORDER BY ABS(v.obs_value - st.mean_val) DESC
LIMIT 20;
