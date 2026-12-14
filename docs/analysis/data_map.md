# Описание предметной области и карта данных

## Исходные данные

| Параметр | Значение |
|---|---|
| Источник | Международный валютный фонд, Statistics Department, набор Financial Soundness Indicators |
| Основной файл | Observation per row: 1 431 598 строк, 46 столбцов, 647 МБ |
| Дата публикации | 2026-11-29 |

## Предметная область

Датасет Financial Soundness Indicators (FSI) Международного валютного фонда описывает финансовую устойчивость банковского и других финансовых секторов 144 стран. В нём собраны стандартизированные данные из балансов и отчётов о доходах кредитных организаций, страховых компаний, пенсионных и денежных фондов, домохозяйств и нефинансовых корпораций, приведённые к единой методологии (FSI Compilation Guide 2019).

Автоматизируются сбор, систематизация и сравнение финансовых показателей: вместо ручного анализа тысяч разрозненных национальных отчётов аналитик получает единые временные ряды с годовой, квартальной и месячной частотой за период с 1995 года. Пользователи системы — аналитики МВФ, сотрудники центральных банков, органы финансового надзора, экономические исследователи и рейтинговые агентства.

На основе данных принимаются решения о предотвращении банковских кризисов, об ужесточении или смягчении требований к капиталу банков, о корректировке экономической политики для снижения системных рисков. Данные позволяют заранее замечать нехватку ликвидности у банков, рост доли проблемных кредитов и концентрацию рисков.

## Карта данных

Источник: **A** — Observation per row (исходный файл), **П** — производное значение.
Столбец «Примечание» — класс данных по разделу 4. Обязательность указана для модели (строки с пропусками отбрасываются, см. T1).

| Источник | Сущность | Атрибут | Тип данных | Пример значения | Обязательность | Уникальность | Примечание |
|---|---|---|---|---|---|---|---|
| A: COUNTRY | country | country_name | VARCHAR(100) | Kosovo, Republic of | Да | Да | Открытые |
| A: код страны | country | iso3_code | CHAR(3) | PER | Да | Да | Открытые |
| A: SECTOR | sector | sector_name | VARCHAR(64) | Deposit takers | Да | Да | Открытые |
| A: код сектора | sector | sector_code | VARCHAR(10) | S12CFSI | Да | Да | Открытые |
| A: UNIT | unit | unit_name | VARCHAR(32) | Domestic currency | Да | Да | Открытые |
| A: SCALE | unit | scale_name | VARCHAR(16) | Millions | Да | Нет | Открытые |
| A: FREQUENCY | frequency | freq_name | VARCHAR(16) | Quarterly | Да | Да | Открытые |
| П: по FREQUENCY | frequency | freq_code | CHAR(1) | Q | Да | Да | Открытые |
| П: по FREQUENCY | frequency | months_in_period | SMALLINT | 3 | Да | Нет | Открытые |
| A: INDICATOR | indicator | indicator_name | VARCHAR(255) | Total financial system assets, Domestic currency | Да | Да | Открытые |
| A: UNIT | indicator | unit_id | SMALLINT | 1 | Да | Нет | Открытые |
| A: код показателя | indicator | indicator_code | VARCHAR(32) | T1KXCSD_XDC | Нет | Да | Открытые |
| A: COUNTRY, SECTOR, INDICATOR, FREQUENCY | series | country_id, sector_id, indicator_id, freq_code | SMALLINT, CHAR(1) | (87, 3, 214, A): идентификаторов страны, сектора и показателя в справочниках и код частоты | Да | Да (вместе) | Открытые |
| A: TIME_PERIOD | observation | period_start | DATE | 2017-Q4 → 2017-10-01 | Да | Да (с series_id) | Открытые |
| A: OBS_VALUE | observation | obs_value | NUMERIC(26,10) | 9595427377378870 | Да | Нет | Открытые |
| A: PUBLISHER | dataset_meta | publisher | VARCHAR(64) | International Monetary Fund (IMF) | Да | Нет | Открытые |
| A: DEPARTMENT | dataset_meta | department | VARCHAR(64) | Statistics Department (STA) | Нет | Нет | Открытые |
| A: CONTACT_POINT | dataset_meta | contact_point | VARCHAR(100) | datahelp@imf.org | Нет | Нет | Открытые (служебный адрес организации, не ПДн) |
| A: TOPIC_DATASET | dataset_meta | topic | VARCHAR(64) | Financial sector stability | Нет | Нет | Открытые |
| A: LANGUAGE | dataset_meta | language | VARCHAR(16) | English | Да | Нет | Открытые |
| A: METHODOLOGY | dataset_meta | methodology | VARCHAR(128) | FSI Compilation Guide 2019 | Нет | Нет | Открытые |
| A: ACCESS_SHARING_LEVEL | dataset_meta | access_sharing_level | VARCHAR(32) | Public (Unrestricted) | Да | Нет | Открытые |
| A: SECURITY_CLASSIFICATION | dataset_meta | security_classification | VARCHAR(32) | Public or Unrestricted | Да | Нет | Открытые |
| A: PUBLICATION_DATE, UPDATE_DATE | dataset_meta | publication_date, update_date | TIMESTAMPTZ | 2026-11-29 06:54:40 UTC (округлено до секунд) | Да | Нет | Открытые |
| A: TOPIC | не переносится | — | — | Financial sector stability | — | — | Дублирует TOPIC_DATASET, значение уже сохранено в dataset_meta.topic |
| A: 26 пустых столбцов | не переносятся | PRECISION, DEFINITION, LICENSE, … | — | — | — | — | Данных нет |