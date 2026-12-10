CREATE SCHEMA IF NOT EXISTS fsi;
SET search_path TO fsi, public;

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

CREATE TABLE observation (
    series_id    INTEGER        NOT NULL,
    period_start DATE           NOT NULL,
    obs_value    NUMERIC(26,10) NOT NULL,
    CONSTRAINT pk_observation PRIMARY KEY (series_id, period_start),
    CONSTRAINT fk_observation_series FOREIGN KEY (series_id)
        REFERENCES series (series_id) ON DELETE RESTRICT,
    CONSTRAINT ck_observation_first_day CHECK (EXTRACT(DAY FROM period_start) = 1),
    CONSTRAINT ck_observation_period_range
        CHECK (period_start BETWEEN DATE '1990-01-01' AND DATE '2100-12-01')
);


-- =====================================================================
-- АУДИТ
-- Единая журнальная таблица: кто, когда и как изменил данные.
-- Журнал только дописывается (UPDATE/DELETE/TRUNCATE запрещены триггером).
-- Снимки строк хранятся в JSONB, поэтому одна таблица обслуживает все
-- таблицы схемы, а изменение структуры таблиц не ломает журнал.
-- =====================================================================
CREATE TABLE audit_log (
    audit_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    table_name  VARCHAR(63)  NOT NULL,                  -- имя таблицы (max длина идентификатора PostgreSQL)
    operation   CHAR(1)      NOT NULL,                  -- I / U / D
    record_pk   JSONB        NOT NULL,                  -- первичный ключ строки, например {"country_id": 5}
    old_data    JSONB,                                  -- строка до изменения (U, D)
    new_data    JSONB,                                  -- строка после изменения (I, U)
    changed_by  VARCHAR(63)  NOT NULL DEFAULT current_user,
    app_name    VARCHAR(64)  NOT NULL DEFAULT current_setting('application_name'),
    txid        BIGINT       NOT NULL DEFAULT txid_current(),  -- объединяет изменения одной транзакции
    changed_at  TIMESTAMPTZ  NOT NULL DEFAULT now(),
    CONSTRAINT ck_audit_operation CHECK (operation IN ('I', 'U', 'D')),
    CONSTRAINT ck_audit_snapshots CHECK (
           (operation = 'I' AND old_data IS NULL     AND new_data IS NOT NULL)
        OR (operation = 'U' AND old_data IS NOT NULL AND new_data IS NOT NULL)
        OR (operation = 'D' AND old_data IS NOT NULL AND new_data IS NULL))
);

-- =====================================================================
-- ИНДЕКСЫ
-- PK и UNIQUE автоматически создают B-tree индексы:
--   observation (series_id, period_start) — временной ряд одной серии
--   series (country_id, sector_id, indicator_id, freq_code) — поиск ряда,
--     левый префикс country_id обслуживает запросы от страны
-- Ниже — индексы под запросы, которые PK/UNIQUE не покрывают.
-- =====================================================================

-- Срез по периоду по всем рядам. B-tree выбран как универсальный;
-- BRIN можно проверить на этапе оптимизации.
CREATE INDEX idx_observation_period ON observation (period_start);

-- Сравнение показателя между странами: в UNIQUE-индексе ряда показатель не в начале.
CREATE INDEX idx_series_indicator ON series (indicator_id, country_id);

-- Индексы под внешние ключи (JOIN и проверки целостности); селективность низкая.
CREATE INDEX idx_series_sector  ON series (sector_id);
CREATE INDEX idx_indicator_unit ON indicator (unit_id);

-- =====================================================================
-- КОММЕНТАРИИ. Класс данных: открытые — источник помечен Public [T2];
-- персональных данных по 152-ФЗ нет, сведений о физических лицах нет [T7].
-- =====================================================================
COMMENT ON SCHEMA fsi IS 'IMF Financial Soundness Indicators: нормализованная модель наблюдений';

COMMENT ON TABLE dataset_meta IS 'Паспорт выгрузки. Класс данных: открытые.';
COMMENT ON TABLE country      IS 'Справочник стран и экономик (144). Класс данных: открытые.';
COMMENT ON TABLE sector       IS 'Справочник секторов экономики (11). Класс данных: открытые.';
COMMENT ON TABLE unit         IS 'Единицы измерения и масштаб (5). Класс данных: открытые.';
COMMENT ON TABLE frequency    IS 'Периодичность A/Q/M. Класс данных: открытые.';
COMMENT ON TABLE indicator    IS 'Справочник показателей (552). Единица определяется показателем. Класс данных: открытые.';
COMMENT ON TABLE series       IS 'Временной ряд: страна + сектор + показатель + частота (≈44 400). Класс данных: открытые.';
COMMENT ON TABLE observation  IS 'Значение ряда за период (≈1 429 800, уточнится после загрузки). Класс данных: открытые.';

COMMENT ON COLUMN dataset_meta.contact_point IS 'Служебный адрес организации (datahelp@imf.org), не ПДн физического лица.';
COMMENT ON COLUMN country.iso3_code          IS 'ISO-код найден для всех 144 стран, обязателен';
COMMENT ON COLUMN sector.sector_code         IS 'Код сектора из второй выгрузки; обязателен.';
COMMENT ON COLUMN unit.scale_name            IS 'Масштаб значений: Millions (денежные) или Units (Percent, Basis points).';
COMMENT ON COLUMN observation.period_start   IS 'Первый день периода; тип периода определяется частотой ряда.';
COMMENT ON COLUMN observation.obs_value      IS 'Значение в единицах unit показателя с учётом масштаба; может быть отрицательным.';