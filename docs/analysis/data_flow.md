# Поток данных (числа приблизительные):

```mermaid
flowchart LR
    A[Observation per row, 1 431 598 строк] --> C{Входной контроль}
    C -->|пропуски в ключевых полях, ≈384 строки| X[Не входят в модель]
    C -->|пустой SCALE, Angola, 1 413 строк| X
    C -->|≈1 429 800 строк| D[Нормализация и преобразование]
    D --> E[(country, sector, unit, frequency, indicator)]
    D --> F[(series)]
    D --> G[(observation)]
    A -. константные столбцы .-> H[(dataset_meta)]
```