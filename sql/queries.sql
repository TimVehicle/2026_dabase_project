-- ============================================================================
-- АНАЛИТИЧЕСКИЕ SQL-ЗАПРОСЫ ДЛЯ ДАТАСЕТА IMF FSI
-- Схема public. Запросы 1, 2, 4, 5 читают плоское представление v_observation_flat
-- (см. schema.sql); запрос 3 написан на базовых таблицах (JOIN и GROUP BY явно),
-- запрос 6 считает статистику по рядам на базовых таблицах.
--
-- В датасете нет готовых коэффициентов: хранятся абсолютные суммы (в млн национальной
-- валюты). Коэффициенты считаются как отношение двух показателей одной страны,
-- сектора, частоты и периода:
--   NPL ratio             = Nonperforming loans / Gross loans * 100
--   Capital adequacy      = Total regulatory capital / Risk-weighted assets * 100
--   Liquidity ratio       = Liquid assets / Short term liabilities * 100
--   ROA                   = Annualized net income after taxes / Average total assets * 100
-- Суммы в разных валютах несопоставимы, поэтому страны сравниваются только по коэффициентам.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Запрос с CTE и JOIN
-- Цель: ТОП-5 стран по рентабельности активов (ROA) банковского сектора за последний
-- год, по которому данные есть не менее чем у 20 стран, с указанием объёма выданных
-- кредитов. (Адаптация задачи "ТОП-5 заёмщиков по чистой прибыли и сумме кредитов")
-- ----------------------------------------------------------------------------
WITH roa AS (
    SELECT n.country_name,
           n.period_start,
           n.obs_value / NULLIF(a.obs_value, 0) * 100 AS roa_pct
    FROM v_observation_flat n
    JOIN v_observation_flat a
      ON a.country_name = n.country_name
     AND a.sector_name  = n.sector_name
     AND a.freq_name    = n.freq_name
     AND a.period_start = n.period_start
    WHERE n.sector_name    = 'Deposit takers'
      AND n.freq_name      = 'Annual'
      AND n.indicator_name = 'Annualized net income after taxes, Domestic currency'
      AND a.indicator_name = 'Average total assets, Domestic currency'
),
latest_year AS (
    SELECT MAX(period_start) AS period_start
    FROM (
        SELECT period_start FROM roa GROUP BY period_start HAVING COUNT(*) >= 20
    ) y
),
loans AS (
    SELECT l.country_name, l.period_start, l.obs_value AS gross_loans
    FROM v_observation_flat l
    WHERE l.sector_name    = 'Deposit takers'
      AND l.freq_name      = 'Annual'
      AND l.indicator_name = 'Gross loans, Assets, Domestic currency'
)
SELECT
    r.country_name,
    EXTRACT(YEAR FROM r.period_start)::int AS report_year,
    ROUND(r.roa_pct::numeric, 2)           AS roa_pct,
    ROUND(l.gross_loans::numeric, 0)       AS gross_loans_mln_local_currency
FROM roa r
JOIN latest_year ly ON ly.period_start = r.period_start
LEFT JOIN loans l ON l.country_name = r.country_name AND l.period_start = r.period_start
ORDER BY r.roa_pct DESC NULLS LAST
LIMIT 5;


-- ----------------------------------------------------------------------------
-- 2. Запрос с оконными функциями
-- Цель: найти банковские системы, где доля проблемных кредитов (NPL) превышает 10%,
-- с местом в рейтинге года, средним по году и изменением к предыдущему году.
-- (Адаптация задачи "обеспечение < 80% от суммы кредита" - индикатор высокого риска)
-- ----------------------------------------------------------------------------
WITH npl AS (
    SELECT n.country_name,
           n.period_start,
           n.obs_value / NULLIF(g.obs_value, 0) * 100 AS npl_ratio_pct
    FROM v_observation_flat n
    JOIN v_observation_flat g
      ON g.country_name = n.country_name
     AND g.sector_name  = n.sector_name
     AND g.freq_name    = n.freq_name
     AND g.period_start = n.period_start
    WHERE n.sector_name    = 'Deposit takers'
      AND n.freq_name      = 'Annual'
      AND n.indicator_name = 'Nonperforming loans, Domestic currency'
      AND g.indicator_name = 'Gross loans, Assets, Domestic currency'
),
ranked AS (
    SELECT country_name,
           EXTRACT(YEAR FROM period_start)::int AS report_year,
           npl_ratio_pct,
           RANK() OVER (PARTITION BY period_start ORDER BY npl_ratio_pct DESC) AS rank_in_year,
           AVG(npl_ratio_pct) OVER (PARTITION BY period_start)                 AS avg_in_year,
           npl_ratio_pct - LAG(npl_ratio_pct) OVER (PARTITION BY country_name ORDER BY period_start) AS change_pp
    FROM npl
)
SELECT country_name,
       report_year,
       ROUND(npl_ratio_pct::numeric, 2) AS npl_ratio_pct,
       rank_in_year,
       ROUND(avg_in_year::numeric, 2)   AS avg_npl_in_year_pct,
       ROUND(change_pp::numeric, 2)     AS change_vs_prev_year_pp
FROM ranked
WHERE npl_ratio_pct > 10
ORDER BY report_year DESC, npl_ratio_pct DESC;


-- ----------------------------------------------------------------------------
-- 3. Запрос с JOIN и GROUP BY (на выбор)
-- Цель: покрытие данных по секторам и периодичности за последние 5 лет датасета:
-- сколько стран, рядов и наблюдений, за какой период. Показывает, по каким секторам
-- данных достаточно для анализа. Написан на базовых таблицах: связь рядов и наблюдений
-- идёт через series_observation. Условие по периоду без функции над колонкой,
-- чтобы работал индекс idx_observation_period.
-- ----------------------------------------------------------------------------
SELECT
    sec.sector_name,
    f.freq_name,
    COUNT(DISTINCT s.country_id) AS countries,
    COUNT(DISTINCT s.series_id)  AS series_count,
    COUNT(*)                     AS observations,
    MIN(o.period_start)          AS first_period,
    MAX(o.period_start)          AS last_period
FROM observation o
JOIN series_observation so ON so.observation_id = o.observation_id
JOIN series s              ON s.series_id       = so.series_id
JOIN sector sec            ON sec.sector_id     = s.sector_id
JOIN frequency f           ON f.freq_code       = s.freq_code
WHERE o.period_start >= (SELECT MAX(period_start) - INTERVAL '5 years' FROM observation)
GROUP BY sec.sector_name, f.freq_name
ORDER BY observations DESC;


-- ----------------------------------------------------------------------------
-- 4. Создание и работа с материализованным представлением (MATERIALIZED VIEW)
-- Цель: витрина для дашборда финансовой устойчивости: по каждой стране и сектору
-- последние доступные значения достаточности капитала, доли проблемных кредитов и
-- ликвидности (коэффициенты считаются из абсолютных показателей на один и тот же период)
-- и оценка уровня риска.
-- (Адаптация задачи "витрина по заёмщикам, фин. показателям и кредитной нагрузке")
-- Правила риска: высокий - NPL > 10% или достаточность капитала < 8%; средний - NPL > 5%
-- или достаточность капитала < 12%; если обе метрики неизвестны - "Нет данных".
-- ----------------------------------------------------------------------------
CREATE MATERIALIZED VIEW mv_financial_stability_dashboard AS
WITH wide AS (
    SELECT v.country_name, v.sector_name, v.freq_name, v.period_start,
           MAX(v.obs_value) FILTER (WHERE v.indicator_name = 'Nonperforming loans, Domestic currency')        AS npl,
           MAX(v.obs_value) FILTER (WHERE v.indicator_name = 'Gross loans, Assets, Domestic currency')        AS gross_loans,
           MAX(v.obs_value) FILTER (WHERE v.indicator_name = 'Total regulatory capital, Domestic currency')   AS capital,
           MAX(v.obs_value) FILTER (WHERE v.indicator_name = 'Risk-weighted assets, Domestic currency')       AS rwa,
           MAX(v.obs_value) FILTER (WHERE v.indicator_name = 'Liquid assets, Domestic currency')              AS liquid_assets,
           MAX(v.obs_value) FILTER (WHERE v.indicator_name = 'Short term liabilities, Domestic currency')     AS short_liabilities
    FROM v_observation_flat v
    WHERE v.indicator_name IN (
        'Nonperforming loans, Domestic currency',
        'Gross loans, Assets, Domestic currency',
        'Total regulatory capital, Domestic currency',
        'Risk-weighted assets, Domestic currency',
        'Liquid assets, Domestic currency',
        'Short term liabilities, Domestic currency')
    GROUP BY v.country_name, v.sector_name, v.freq_name, v.period_start
),
ratios AS (
    SELECT country_name, sector_name, period_start,
           npl / NULLIF(gross_loans, 0) * 100            AS npl_ratio_pct,
           capital / NULLIF(rwa, 0) * 100                AS capital_adequacy_pct,
           liquid_assets / NULLIF(short_liabilities, 0) * 100 AS liquidity_ratio_pct
    FROM wide
),
latest AS (
    SELECT country_name, sector_name,
           (ARRAY_AGG(capital_adequacy_pct ORDER BY period_start DESC)
                FILTER (WHERE capital_adequacy_pct IS NOT NULL))[1] AS capital_adequacy_pct,
           (ARRAY_AGG(npl_ratio_pct ORDER BY period_start DESC)
                FILTER (WHERE npl_ratio_pct IS NOT NULL))[1]        AS npl_ratio_pct,
           (ARRAY_AGG(liquidity_ratio_pct ORDER BY period_start DESC)
                FILTER (WHERE liquidity_ratio_pct IS NOT NULL))[1]  AS liquidity_ratio_pct,
           MAX(period_start) FILTER (WHERE capital_adequacy_pct IS NOT NULL
                                        OR npl_ratio_pct IS NOT NULL
                                        OR liquidity_ratio_pct IS NOT NULL) AS last_period
    FROM ratios
    GROUP BY country_name, sector_name
)
SELECT
    country_name,
    sector_name,
    ROUND(capital_adequacy_pct::numeric, 2) AS capital_adequacy_pct,
    ROUND(npl_ratio_pct::numeric, 2)        AS npl_ratio_pct,
    ROUND(liquidity_ratio_pct::numeric, 2)  AS liquidity_ratio_pct,
    last_period,
    CASE
        WHEN npl_ratio_pct IS NULL AND capital_adequacy_pct IS NULL THEN 'Нет данных'
        WHEN npl_ratio_pct > 10 OR capital_adequacy_pct < 8          THEN 'Высокий риск'
        WHEN npl_ratio_pct > 5  OR capital_adequacy_pct < 12         THEN 'Средний риск'
        ELSE 'Низкий риск'
    END AS risk_level
FROM latest
WHERE last_period IS NOT NULL;

-- Уникальный индекс витрины: нужен для REFRESH ... CONCURRENTLY и точечных выборок
CREATE UNIQUE INDEX uq_mv_fsd_country_sector
    ON mv_financial_stability_dashboard (country_name, sector_name);

-- Обновление витрины (по расписанию или после загрузки данных):
REFRESH MATERIALIZED VIEW mv_financial_stability_dashboard;
-- Без блокировки чтения (после первого наполнения):
-- REFRESH MATERIALIZED VIEW CONCURRENTLY mv_financial_stability_dashboard;


-- ----------------------------------------------------------------------------
-- 5. Запрос с оконной функцией LAG (временные ряды)
-- Цель: годовая динамика (Year-over-Year, YoY) общих активов банковского сектора
-- в национальной валюте (номинальная, без поправки на инфляцию).
-- ----------------------------------------------------------------------------
SELECT
    v.country_name,
    EXTRACT(YEAR FROM v.period_start)::int AS report_year,
    v.obs_value AS total_assets_mln,
    LAG(v.obs_value) OVER w AS prev_year_assets_mln,
    ROUND(
        ((v.obs_value - LAG(v.obs_value) OVER w)
        / NULLIF(LAG(v.obs_value) OVER w, 0) * 100)::numeric, 2
    ) AS yoy_growth_pct
FROM v_observation_flat v
WHERE v.sector_name    = 'Deposit takers'
  AND v.freq_name      = 'Annual'
  AND v.indicator_name = 'Total assets, Assets, Domestic currency'
WINDOW w AS (PARTITION BY v.series_id ORDER BY v.period_start)
ORDER BY v.country_name, report_year;


-- ----------------------------------------------------------------------------
-- 6. Запрос на поиск аномалий (Data Quality)
-- Цель: найти наблюдения, отклоняющиеся более чем на 3 стандартных отклонения от
-- среднего своего же ряда (ряд = одна страна, сектор, показатель, частота, поэтому
-- единица измерения у всех значений одна). Рассматриваются ряды не короче 12 точек.
-- Статистика по рядам считается на базовых таблицах, названия подтягиваются
-- только для найденных выбросов.
-- ----------------------------------------------------------------------------
WITH stats AS (
    SELECT so.series_id,
           AVG(o.obs_value)         AS mean_val,
           STDDEV_SAMP(o.obs_value) AS stddev_val
    FROM series_observation so
    JOIN observation o ON o.observation_id = so.observation_id
    GROUP BY so.series_id
    HAVING COUNT(*) >= 12
)
SELECT
    v.country_name,
    v.sector_name,
    v.indicator_name,
    v.freq_name,
    v.period_start,
    v.obs_value AS anomalous_value,
    ROUND(st.mean_val::numeric, 2) AS series_mean,
    ROUND(((v.obs_value - st.mean_val) / st.stddev_val)::numeric, 1) AS z_score
FROM v_observation_flat v
JOIN stats st ON st.series_id = v.series_id
WHERE st.stddev_val > 0
  AND ABS(v.obs_value - st.mean_val) > 3 * st.stddev_val
ORDER BY ABS(v.obs_value - st.mean_val) / st.stddev_val DESC
LIMIT 20;