-- Основные таблицы лежат в схеме public, таблица аудита - в отдельной схеме audit
CREATE SCHEMA IF NOT EXISTS audit;
SET search_path TO public;

CREATE TABLE dataset_meta (
    dataset_id              SMALLINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_file             VARCHAR(128) NOT NULL,
    publisher               VARCHAR(64)  NOT NULL,      -- в данных max 33
    department              VARCHAR(64),                -- max 27
    contact_point           VARCHAR(100),               -- служебный e-mail организации
    topic                   VARCHAR(64),                -- TOPIC_DATASET, max 26
    language                VARCHAR(16)  NOT NULL,      -- max 7
    methodology             VARCHAR(128),
    access_sharing_level    VARCHAR(32)  NOT NULL,      -- 'Public (Unrestricted)' [T2]
    security_classification VARCHAR(32)  NOT NULL,      -- 'Public or Unrestricted' [T2]
    publication_date        TIMESTAMPTZ  NOT NULL,      -- источник: UTC, наносекунды
    update_date             TIMESTAMPTZ  NOT NULL,
    CONSTRAINT uq_dataset_meta_source UNIQUE (source_file, publication_date),
    CONSTRAINT ck_dataset_meta_dates  CHECK (update_date >= publication_date)
);

CREATE TABLE country (
    country_id   SMALLINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    country_name VARCHAR(100) NOT NULL,                 -- max 63
    iso3_code    CHAR(3)      NOT NULL,
    CONSTRAINT uq_country_name UNIQUE (country_name),
    CONSTRAINT uq_country_iso3 UNIQUE (iso3_code),
    CONSTRAINT ck_country_iso3 CHECK (iso3_code ~ '^[A-Z]{3}$')
);

CREATE TABLE sector (
    sector_id   SMALLINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sector_name VARCHAR(64) NOT NULL,                   -- max 35
    sector_code VARCHAR(10) NOT NULL,                   -- например S12CFSI (max 7)
    CONSTRAINT uq_sector_name UNIQUE (sector_name),
    CONSTRAINT uq_sector_code UNIQUE (sector_code),
    CONSTRAINT ck_sector_code CHECK (sector_code ~ '^S[0-9A-Z]{1,9}$')
);

CREATE TABLE unit (
    unit_id    SMALLINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    unit_name  VARCHAR(32) NOT NULL,                    -- max 17
    scale_name VARCHAR(16) NOT NULL,                    -- max 8
    CONSTRAINT uq_unit_name  UNIQUE (unit_name),
    CONSTRAINT ck_unit_scale CHECK (scale_name IN ('Millions', 'Units'))
);

CREATE TABLE frequency (
    freq_code        CHAR(1) PRIMARY KEY,
    freq_name        VARCHAR(16) NOT NULL,              -- max 9
    months_in_period SMALLINT    NOT NULL,
    CONSTRAINT uq_frequency_name UNIQUE (freq_name),
    CONSTRAINT ck_frequency_pair CHECK (
           (freq_code = 'A' AND months_in_period = 12)
        OR (freq_code = 'Q' AND months_in_period = 3)
        OR (freq_code = 'M' AND months_in_period = 1))
);

CREATE TABLE indicator (
    indicator_id   SMALLINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    indicator_name VARCHAR(255) NOT NULL,               -- max 143
    unit_id        SMALLINT     NOT NULL,
    indicator_code VARCHAR(32),                         -- известен для 543 показателей [T5], max 21
    CONSTRAINT uq_indicator_name UNIQUE (indicator_name),
    CONSTRAINT uq_indicator_code UNIQUE (indicator_code),
    CONSTRAINT fk_indicator_unit FOREIGN KEY (unit_id)
        REFERENCES unit (unit_id) ON UPDATE CASCADE ON DELETE RESTRICT
);

CREATE TABLE series (
    series_id    INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    dataset_id   SMALLINT NOT NULL,
    country_id   SMALLINT NOT NULL,
    sector_id    SMALLINT NOT NULL,
    indicator_id SMALLINT NOT NULL,
    freq_code    CHAR(1)  NOT NULL,
    CONSTRAINT uq_series_key UNIQUE (country_id, sector_id, indicator_id, freq_code),
    CONSTRAINT fk_series_dataset   FOREIGN KEY (dataset_id)   REFERENCES dataset_meta (dataset_id) ON DELETE RESTRICT,
    CONSTRAINT fk_series_country   FOREIGN KEY (country_id)   REFERENCES country (country_id)     ON DELETE RESTRICT,
    CONSTRAINT fk_series_sector    FOREIGN KEY (sector_id)    REFERENCES sector (sector_id)       ON DELETE RESTRICT,
    CONSTRAINT fk_series_indicator FOREIGN KEY (indicator_id) REFERENCES indicator (indicator_id) ON DELETE RESTRICT,
    CONSTRAINT fk_series_frequency FOREIGN KEY (freq_code)    REFERENCES frequency (freq_code)    ON DELETE RESTRICT
);

-- Наблюдение теперь самостоятельная сущность со своим суррогатным ключом.
-- Принадлежность к рядам задаётся связующей таблицей series_observation (M:N).
CREATE TABLE observation (
    observation_id BIGINT         GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    period_start   DATE           NOT NULL,
    obs_value      NUMERIC(26,10) NOT NULL,
    CONSTRAINT ck_observation_first_day CHECK (EXTRACT(DAY FROM period_start) = 1),
    CONSTRAINT ck_observation_period_range
        CHECK (period_start BETWEEN DATE '1990-01-01' AND DATE '2100-12-01')
);

-- Связующая таблица: один ряд содержит много наблюдений,
-- одно наблюдение может входить в много рядов.
CREATE TABLE series_observation (
    series_id      INTEGER NOT NULL,
    observation_id BIGINT  NOT NULL,
    CONSTRAINT pk_series_observation PRIMARY KEY (series_id, observation_id),
    CONSTRAINT fk_so_series      FOREIGN KEY (series_id)      REFERENCES series (series_id)           ON DELETE RESTRICT,
    CONSTRAINT fk_so_observation FOREIGN KEY (observation_id) REFERENCES observation (observation_id) ON DELETE RESTRICT
);

-- Таблица аудита (перенесена из triggers_functions.sql), схема audit
CREATE TABLE audit.audit_log (
    log_id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    table_name   VARCHAR(64) NOT NULL,
    operation    VARCHAR(10) NOT NULL,                  -- INSERT, UPDATE, DELETE
    performed_by VARCHAR(64) DEFAULT SESSION_USER,
    performed_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP,
    old_data     JSONB,
    new_data     JSONB
);


-- =====================================================================
-- ИНДЕКСЫ
-- PK и UNIQUE автоматически создают B-tree индексы:
--   series_observation (series_id, observation_id) — наблюдения одного ряда
--   series (country_id, sector_id, indicator_id, freq_code) — поиск ряда,
--     левый префикс country_id обслуживает запросы от страны
-- Ниже — индексы под запросы, которые PK/UNIQUE не покрывают.
-- =====================================================================

-- Срез по периоду по всем рядам. B-tree выбран как универсальный;
-- BRIN можно проверить на этапе оптимизации.
CREATE INDEX idx_observation_period ON observation (period_start);

-- Обратное направление связи M:N: в каких рядах участвует наблюдение.
CREATE INDEX idx_so_observation ON series_observation (observation_id);

-- Сравнение показателя между странами: в UNIQUE-индексе ряда показатель не в начале.
CREATE INDEX idx_series_indicator ON series (indicator_id, country_id);

-- Индексы под внешние ключи (JOIN и проверки целостности); селективность низкая.
CREATE INDEX idx_series_sector  ON series (sector_id);
CREATE INDEX idx_indicator_unit ON indicator (unit_id);

-- =====================================================================
-- КОММЕНТАРИИ. Класс данных: открытые — источник помечен Public [T2];
-- персональных данных по 152-ФЗ нет, сведений о физических лицах нет [T7].
-- =====================================================================
COMMENT ON SCHEMA audit IS 'Схема аудита изменений (журнал audit_log)';

COMMENT ON TABLE dataset_meta IS 'Паспорт выгрузки. Класс данных: открытые.';
COMMENT ON TABLE country      IS 'Справочник стран и экономик (144). Класс данных: открытые.';
COMMENT ON TABLE sector       IS 'Справочник секторов экономики (11). Класс данных: открытые.';
COMMENT ON TABLE unit         IS 'Единицы измерения и масштаб (5). Класс данных: открытые.';
COMMENT ON TABLE frequency    IS 'Периодичность A/Q/M. Класс данных: открытые.';
COMMENT ON TABLE indicator    IS 'Справочник показателей (552). Единица определяется показателем. Класс данных: открытые.';
COMMENT ON TABLE series       IS 'Временной ряд: страна + сектор + показатель + частота (≈44 400). Класс данных: открытые.';
COMMENT ON TABLE observation  IS 'Значение за период (≈1 429 800, уточнится после загрузки). К рядам привязывается через series_observation. Класс данных: открытые.';
COMMENT ON TABLE series_observation IS 'Связь многие-ко-многим между series и observation. Класс данных: открытые.';
COMMENT ON TABLE audit.audit_log IS 'Журнал аудита изменений dataset_meta (JSONB до/после). Доступ ограничен RLS.';

COMMENT ON COLUMN dataset_meta.contact_point IS 'Служебный адрес организации (datahelp@imf.org), не ПДн физического лица.';
COMMENT ON COLUMN country.iso3_code          IS 'ISO-код найден для всех 144 стран, обязателен';
COMMENT ON COLUMN sector.sector_code         IS 'Код сектора из второй выгрузки; обязателен.';
COMMENT ON COLUMN unit.scale_name            IS 'Масштаб значений: Millions (денежные) или Units (Percent, Basis points).';
COMMENT ON COLUMN observation.period_start   IS 'Первый день периода; тип периода определяется частотой ряда.';
COMMENT ON COLUMN observation.obs_value      IS 'Значение в единицах unit показателя с учётом масштаба; может быть отрицательным.';

-- =====================================================================
-- ПРЕДСТАВЛЕНИЕ
-- Плоский вид наблюдений со всеми справочниками. Скрывает цепочку из 7 JOIN
-- (series_observation -> series -> справочники) и используется в queries.sql.
-- security_invoker (PostgreSQL 15+): права проверяются от имени вызывающего,
-- а не владельца представления.
-- =====================================================================
CREATE VIEW v_observation_flat
WITH (security_invoker = true) AS
SELECT
    c.country_name,
    c.iso3_code,
    sec.sector_name,
    i.indicator_name,
    i.indicator_code,
    u.unit_name,
    u.scale_name,
    f.freq_name,
    o.period_start,
    o.obs_value,
    s.series_id,
    o.observation_id
FROM series_observation so
JOIN series      s   ON s.series_id      = so.series_id
JOIN observation o   ON o.observation_id = so.observation_id
JOIN country     c   ON c.country_id     = s.country_id
JOIN sector      sec ON sec.sector_id    = s.sector_id
JOIN indicator   i   ON i.indicator_id   = s.indicator_id
JOIN unit        u   ON u.unit_id        = i.unit_id
JOIN frequency   f   ON f.freq_code      = s.freq_code;

COMMENT ON VIEW v_observation_flat IS 'Плоское представление наблюдений со справочниками. Класс данных: открытые.';
