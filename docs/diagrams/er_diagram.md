# ER-диаграмма

Основные таблицы лежат в схеме `public`, журнал аудита — в схеме `audit`. DDL: [`sql/schema.sql`](../../sql/schema.sql). Описание атрибутов: [`data_map.md`](../analysis/data_map.md).

```mermaid
erDiagram
    dataset_meta ||--o{ series : "выгрузка"
    country ||--o{ series : "страна"
    sector ||--o{ series : "сектор"
    indicator ||--o{ series : "показатель"
    frequency ||--o{ series : "частота"
    unit ||--o{ indicator : "единица"
    series ||--o{ series_observation : "ряд"
    observation ||--o{ series_observation : "наблюдение"

    dataset_meta {
        smallint dataset_id PK
        varchar source_file
        varchar publisher
        varchar language
        varchar access_sharing_level
        varchar security_classification
        timestamptz publication_date
        timestamptz update_date
    }
    country {
        smallint country_id PK
        varchar country_name UK
        char iso3_code UK
    }
    sector {
        smallint sector_id PK
        varchar sector_name UK
        varchar sector_code UK
    }
    unit {
        smallint unit_id PK
        varchar unit_name UK
        varchar scale_name
    }
    frequency {
        char freq_code PK
        varchar freq_name UK
        smallint months_in_period
    }
    indicator {
        smallint indicator_id PK
        varchar indicator_name UK
        smallint unit_id FK
        varchar indicator_code UK
    }
    series {
        int series_id PK
        smallint dataset_id FK
        smallint country_id FK
        smallint sector_id FK
        smallint indicator_id FK
        char freq_code FK
    }
    observation {
        bigint observation_id PK
        date period_start
        numeric obs_value
    }
    series_observation {
        int series_id PK, FK
        bigint observation_id PK, FK
    }
```

## Пояснения

- **Справочники** (`country`, `sector`, `unit`, `frequency`, `indicator`) хранят уникальные значения один раз. Единица измерения определяется показателем, поэтому `unit_id` лежит в `indicator`.
- **`series`** — временной ряд: уникальная комбинация (страна, сектор, показатель, частота). Ссылается на справочники и на выгрузку `dataset_meta`.
- **`observation`** — значение за период. Самостоятельная сущность со своим ключом.
- **`series_observation`** — связь «многие ко многим»: ряд содержит много наблюдений, одно наблюдение может входить в несколько рядов. Первичный ключ составной (`series_id`, `observation_id`).
- Все внешние ключи с запретом удаления: справочник или ряд нельзя удалить, пока на них есть ссылки.

## Вне основной схемы

```mermaid
erDiagram
    audit_log {
        bigint log_id PK
        varchar table_name
        varchar operation
        varchar performed_by
        timestamptz performed_at
        jsonb old_data
        jsonb new_data
    }
```

`audit.audit_log` не связана внешними ключами: её заполняет триггер (запись о таблице, операции, авторе, времени и состоянии строки до и после). Класс данных — коммерческая тайна, доступ ограничен (см. [`access_matrix.md`](../analysis/access_matrix.md)).

## Представление

`v_observation_flat` — плоский вид «наблюдение + ряд + все справочники», строится соединением `series_observation`, `series`, `observation`, `country`, `sector`, `indicator`, `unit`, `frequency`. На диаграмме не показано, так как не является таблицей.
