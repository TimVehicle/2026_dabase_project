import math
import os
import random
import time
from contextlib import contextmanager
from datetime import date, datetime

import numpy as np
import pandas as pd
import psycopg
import sqlalchemy

DB = {
    "host": os.getenv("DB_HOST", "localhost"),
    "port": int(os.getenv("DB_PORT", "5432")),
    "dbname": os.getenv("DB_NAME", "project_db"),
}

USERS = {
    "postgres": os.getenv("DB_PASSWORD", "postgres"),
    "fsi_analyst": os.getenv("FSI_ANALYST_PASSWORD", "analyst_secure_pass"),
    "fsi_supervisor": os.getenv("FSI_SUPERVISOR_PASSWORD", "supervisor_secure_pass"),
    "fsi_loader": os.getenv("FSI_LOADER_PASSWORD", "loader_secure_pass"),
    "fsi_dba": os.getenv("FSI_DBA_PASSWORD", "dba_secure_pass"),
}

KEY_COLS = ["COUNTRY", "SECTOR", "INDICATOR", "FREQUENCY", "TIME_PERIOD"]
MAIN_COLS = KEY_COLS + ["OBS_VALUE", "UNIT", "SCALE"]
SERIES_COLS = ["COUNTRY", "SECTOR", "INDICATOR", "FREQUENCY"]

META_COLS = {
    "publisher": "PUBLISHER",
    "department": "DEPARTMENT",
    "contact_point": "CONTACT_POINT",
    "topic": "TOPIC_DATASET",
    "language": "LANGUAGE",
    "methodology": "METHODOLOGY",
    "access_sharing_level": "ACCESS_SHARING_LEVEL",
    "security_classification": "SECURITY_CLASSIFICATION",
    "publication_date": "PUBLICATION_DATE",
    "update_date": "UPDATE_DATE",
}

FREQUENCIES = [("A", "Annual", 12), ("Q", "Quarterly", 3), ("M", "Monthly", 1)]


def dsn(user="postgres"):
    return (f"host={DB['host']} port={DB['port']} dbname={DB['dbname']} "
            f"user={user} password={USERS[user]}")


def connect(user="postgres", autocommit=False):
    return psycopg.connect(dsn(user), autocommit=autocommit)


_ENGINES = {}


def engine(user="postgres"):
    if user not in _ENGINES:
        url = sqlalchemy.engine.URL.create(
            "postgresql+psycopg", username=user, password=USERS[user],
            host=DB["host"], port=DB["port"], database=DB["dbname"])
        _ENGINES[user] = sqlalchemy.create_engine(url, pool_pre_ping=True)
    return _ENGINES[user]


def query_df(sql, params=None, user="fsi_analyst"):
    with engine(user).connect() as conn:
        return pd.read_sql(sqlalchemy.text(sql), conn, params=params)


def scalar(sql, params=None, user="postgres"):
    with connect(user, autocommit=True) as conn:
        return conn.execute(sql, params).fetchone()[0]


def retry(fn, attempts=4, base_delay=1.0, factor=2.0,
          retry_on=(psycopg.OperationalError,), verbose=True):
    for n in range(1, attempts + 1):
        try:
            return fn()
        except retry_on as exc:
            if n == attempts:
                raise
            delay = base_delay * factor ** (n - 1) * (1 + random.random() * 0.1)
            if verbose:
                print(f"попытка {n} не удалась ({type(exc).__name__}: {exc}); пауза {delay:.1f} с")
            time.sleep(delay)


def _strip_categories(s):
    stripped = s.cat.categories.str.strip()
    if stripped.is_unique:
        return s.cat.rename_categories(stripped.tolist())
    return s.astype("string").str.strip().astype("category")


def parse_period(value):
    year = int(value[:4])
    if "-Q" in value:
        return date(year, (int(value[-1]) - 1) * 3 + 1, 1)
    if "-M" in value:
        return date(year, int(value[-2:]), 1)
    return date(year, 1, 1)


def read_source(csv_path):
    cat_cols = [c for c in MAIN_COLS if c != "OBS_VALUE"]
    df = pd.read_csv(csv_path, usecols=MAIN_COLS,
                     dtype={c: "category" for c in cat_cols}, low_memory=False)
    stats = {"raw_rows": len(df)}
    for c in cat_cols:
        df[c] = _strip_categories(df[c])

    ok = df[KEY_COLS + ["OBS_VALUE", "UNIT"]].notna().all(axis=1)
    stats["null_rows"] = int((~ok).sum())
    df = df[ok]

    has_scale = df["SCALE"].notna()
    stats["empty_scale_rows"] = int((~has_scale).sum())
    df = df[has_scale].reset_index(drop=True)

    for c in cat_cols:
        df[c] = df[c].cat.remove_unused_categories()

    periods = df["TIME_PERIOD"].cat.categories
    lookup = np.array([parse_period(p) for p in periods], dtype="datetime64[D]")
    df["period_start"] = pd.to_datetime(lookup[df["TIME_PERIOD"].cat.codes.to_numpy()])
    df = df.drop(columns="TIME_PERIOD")
    stats["rows"] = len(df)
    return df, stats


def _to_dt(value):
    return datetime.fromisoformat(value[:26] + "+00:00")


def read_dataset_meta(csv_path):
    src = list(META_COLS.values())
    raw = pd.read_csv(csv_path, usecols=src, dtype="category", low_memory=False)
    meta = {}
    for field, col in META_COLS.items():
        cats = raw[col].cat.categories
        if len(cats) > 1:
            raise ValueError(f"столбец {col} не константный: {len(cats)} значений")
        meta[field] = str(cats[0]).strip() if len(cats) else None
    meta["publication_date"] = _to_dt(meta["publication_date"])
    meta["update_date"] = _to_dt(meta["update_date"])
    return meta


def read_codes(path):
    codes = pd.read_csv(path, dtype=str)
    return {entity: dict(zip(g["name"], g["code"])) for entity, g in codes.groupby("entity")}


def build_reference(df):
    return {
        "rows": len(df),
        "sum_obs": float(df["OBS_VALUE"].sum()),
        "period_min": df["period_start"].min().date(),
        "period_max": df["period_start"].max().date(),
        "per_country": df["COUNTRY"].astype(str).value_counts().to_dict(),
        "per_sector": df["SECTOR"].astype(str).value_counts().to_dict(),
        "per_year": {int(k): int(v) for k, v in df["period_start"].dt.year.value_counts().items()},
    }


def extract_series_keys(df):
    grp = df.groupby(SERIES_COLS, observed=True, sort=False).ngroup().to_numpy()
    uniq, first = np.unique(grp, return_index=True)
    keys = df.iloc[first][SERIES_COLS].astype(str).reset_index(drop=True)
    keys["grp"] = uniq
    keys["freq_code"] = keys["FREQUENCY"].str[0]
    return grp, keys


def _missing_codes(names, mapping, entity):
    missing = [n for n in names if n not in mapping]
    if missing:
        raise KeyError(f"нет кода для {entity}: {missing[:5]}")


def load_reference_tables(conn, df, codes):
    countries = [str(x) for x in df["COUNTRY"].cat.categories]
    sectors = [str(x) for x in df["SECTOR"].cat.categories]
    units = df[["UNIT", "SCALE"]].drop_duplicates().astype(str)
    indicators = df[["INDICATOR", "UNIT"]].drop_duplicates().astype(str)

    if not units["UNIT"].is_unique:
        raise ValueError("одна единица измерения с разными масштабами")
    if not indicators["INDICATOR"].is_unique:
        raise ValueError("один показатель с разными единицами")
    _missing_codes(countries, codes["country"], "country")
    _missing_codes(sectors, codes["sector"], "sector")

    inserted = {}
    with conn.cursor() as cur:
        cur.executemany(
            "INSERT INTO frequency (freq_code, freq_name, months_in_period) "
            "VALUES (%s, %s, %s) ON CONFLICT DO NOTHING", FREQUENCIES)
        inserted["frequency"] = cur.rowcount

        cur.executemany(
            "INSERT INTO unit (unit_name, scale_name) VALUES (%s, %s) ON CONFLICT DO NOTHING",
            list(units.itertuples(index=False, name=None)))
        inserted["unit"] = cur.rowcount

        cur.executemany(
            "INSERT INTO country (country_name, iso3_code) VALUES (%s, %s) ON CONFLICT DO NOTHING",
            [(n, codes["country"][n]) for n in countries])
        inserted["country"] = cur.rowcount

        cur.executemany(
            "INSERT INTO sector (sector_name, sector_code) VALUES (%s, %s) ON CONFLICT DO NOTHING",
            [(n, codes["sector"][n]) for n in sectors])
        inserted["sector"] = cur.rowcount

        cur.executemany(
            "INSERT INTO indicator (indicator_name, unit_id, indicator_code) "
            "VALUES (%s, (SELECT unit_id FROM unit WHERE unit_name = %s), %s) ON CONFLICT DO NOTHING",
            [(r.INDICATOR, r.UNIT, codes["indicator"].get(r.INDICATOR))
             for r in indicators.itertuples(index=False)])
        inserted["indicator"] = cur.rowcount
    return inserted


def register_dataset(conn, meta, source_file):
    params = {"source_file": source_file, **meta}
    row = conn.execute(
        """
        INSERT INTO dataset_meta (source_file, publisher, department, contact_point, topic, language,
                                  methodology, access_sharing_level, security_classification,
                                  publication_date, update_date)
        VALUES (%(source_file)s, %(publisher)s, %(department)s, %(contact_point)s, %(topic)s, %(language)s,
                %(methodology)s, %(access_sharing_level)s, %(security_classification)s,
                %(publication_date)s, %(update_date)s)
        ON CONFLICT ON CONSTRAINT uq_dataset_meta_source DO NOTHING
        RETURNING dataset_id
        """, params).fetchone()
    if row:
        return row[0], True
    row = conn.execute(
        "SELECT dataset_id FROM dataset_meta WHERE source_file = %s AND publication_date = %s",
        (source_file, meta["publication_date"])).fetchone()
    return row[0], False


def load_series(conn, series_keys, dataset_id):
    text = series_keys[["COUNTRY", "SECTOR", "INDICATOR", "freq_code"]].to_csv(index=False, header=False)
    with conn.cursor() as cur:
        cur.execute("CREATE TEMP TABLE stg_series (country_name text, sector_name text, "
                    "indicator_name text, freq_code char(1)) ON COMMIT DROP")
        with cur.copy("COPY stg_series FROM STDIN (FORMAT csv)") as cp:
            cp.write(text)
        cur.execute(
            """
            INSERT INTO series (dataset_id, country_id, sector_id, indicator_id, freq_code)
            SELECT %s, c.country_id, sec.sector_id, i.indicator_id, st.freq_code
            FROM stg_series st
            JOIN country c ON c.country_name = st.country_name
            JOIN sector sec ON sec.sector_name = st.sector_name
            JOIN indicator i ON i.indicator_name = st.indicator_name
            ON CONFLICT ON CONSTRAINT uq_series_key DO NOTHING
            """, (dataset_id,))
        return cur.rowcount


def attach_series_ids(conn, series_keys):
    rows = conn.execute(
        """
        SELECT s.series_id, c.country_name, sec.sector_name, i.indicator_name, s.freq_code
        FROM series s
        JOIN country c ON c.country_id = s.country_id
        JOIN sector sec ON sec.sector_id = s.sector_id
        JOIN indicator i ON i.indicator_id = s.indicator_id
        """).fetchall()
    db = pd.DataFrame(rows, columns=["series_id", "COUNTRY", "SECTOR", "INDICATOR", "freq_code"])
    merged = series_keys.merge(db, on=["COUNTRY", "SECTOR", "INDICATOR", "freq_code"], how="left")
    if merged["series_id"].isna().any():
        raise ValueError("не для всех рядов найден series_id")
    by_grp = np.empty(int(merged["grp"].max()) + 1, dtype="int64")
    by_grp[merged["grp"].to_numpy()] = merged["series_id"].to_numpy()
    return by_grp


def loaded_count(dataset_id, user="fsi_loader"):
    return scalar(
        "SELECT count(*) FROM series_observation so JOIN series s ON s.series_id = so.series_id "
        "WHERE s.dataset_id = %s", (dataset_id,), user=user)


def plan_load(expected_rows, already_loaded):
    if already_loaded == 0:
        return "fresh"
    if already_loaded >= expected_rows:
        return "skip"
    return "resume"


STAGE_SQL = ("CREATE TEMP TABLE stg_obs (series_id integer, period_start date, "
             "obs_value numeric(26,10), observation_id bigint) ON COMMIT DROP")

SKIP_EXISTING_SQL = """
DELETE FROM stg_obs st
WHERE EXISTS (
    SELECT 1 FROM series_observation so
    JOIN observation o ON o.observation_id = so.observation_id
    WHERE so.series_id = st.series_id AND o.period_start = st.period_start)
"""

ASSIGN_IDS_SQL = ("UPDATE stg_obs SET observation_id = "
                  "nextval(pg_get_serial_sequence('public.observation', 'observation_id'))")


def _load_batch(batch, skip_existing, user):
    text = batch[["series_id", "period_start", "OBS_VALUE"]].to_csv(
        index=False, header=False, date_format="%Y-%m-%d")
    with connect(user) as conn:
        with conn.cursor() as cur:
            cur.execute(STAGE_SQL)
            with cur.copy("COPY stg_obs (series_id, period_start, obs_value) FROM STDIN (FORMAT csv)") as cp:
                cp.write(text)
            skipped = 0
            if skip_existing:
                cur.execute(SKIP_EXISTING_SQL)
                skipped = cur.rowcount
            cur.execute(ASSIGN_IDS_SQL)
            cur.execute("INSERT INTO observation (observation_id, period_start, obs_value) "
                        "OVERRIDING SYSTEM VALUE "
                        "SELECT observation_id, period_start, obs_value FROM stg_obs")
            inserted = cur.rowcount
            cur.execute("INSERT INTO series_observation (series_id, observation_id) "
                        "SELECT series_id, observation_id FROM stg_obs")
    return inserted, skipped


def load_observations(df, mode, batch_size=250_000, user="fsi_loader", attempts=4):
    columns = ["batch", "rows", "inserted", "skipped", "seconds"]
    if mode == "skip":
        return pd.DataFrame(columns=columns)
    skip_existing = mode == "resume"
    log = []
    for no, start in enumerate(range(0, len(df), batch_size), 1):
        batch = df.iloc[start:start + batch_size]
        t0 = time.perf_counter()
        inserted, skipped = retry(lambda: _load_batch(batch, skip_existing, user), attempts=attempts)
        seconds = time.perf_counter() - t0
        log.append({"batch": no, "rows": len(batch), "inserted": inserted,
                    "skipped": skipped, "seconds": round(seconds, 1)})
        print(f"батч {no}: {len(batch):,} строк, вставлено {inserted:,}, "
              f"пропущено {skipped:,}, {seconds:.1f} с")
    return pd.DataFrame(log, columns=columns)


@contextmanager
def trigger_disabled(table="series_observation", trigger="trg_check_observation_quality"):
    with connect("postgres", autocommit=True) as admin:
        admin.execute(f"ALTER TABLE public.{table} DISABLE TRIGGER {trigger}")
        try:
            yield
        finally:
            admin.execute(f"ALTER TABLE public.{table} ENABLE TRIGGER {trigger}")


def trigger_state(table="series_observation", trigger="trg_check_observation_quality"):
    flag = scalar("SELECT tgenabled FROM pg_trigger WHERE tgname = %s AND tgrelid = %s::regclass",
                  (trigger, f"public.{table}"))
    return {"O": "enabled", "D": "disabled"}.get(flag, flag)


def _mismatches(db_counts, ref_counts):
    keys = set(db_counts) | set(ref_counts)
    return sum(1 for k in keys if db_counts.get(k) != ref_counts.get(k))


def run_quality_checks(ref, n_series, user="fsi_analyst"):
    rows = []

    def add(name, expected, actual, ok=None):
        ok = (expected == actual) if ok is None else ok
        rows.append({"проверка": name, "ожидалось": expected, "факт": actual,
                     "результат": "PASS" if ok else "ВНИМАНИЕ"})

    with connect(user, autocommit=True) as conn:
        def one(sql):
            return conn.execute(sql).fetchone()[0]

        add("Строк в observation", ref["rows"], one("SELECT count(*) FROM observation"))
        add("Строк в series_observation", ref["rows"], one("SELECT count(*) FROM series_observation"))
        add("Рядов в series", n_series, one("SELECT count(*) FROM series"))

        db_sum = float(one("SELECT sum(obs_value) FROM observation"))
        add("Сумма obs_value (допуск 1e-9)", ref["sum_obs"], db_sum,
            math.isclose(db_sum, ref["sum_obs"], rel_tol=1e-9))

        add("Пропуски в observation (period_start, obs_value)", 0,
            one("SELECT count(*) FROM observation WHERE period_start IS NULL OR obs_value IS NULL"))
        add("Пропуски в ключевых полях series", 0,
            one("SELECT count(*) FROM series WHERE country_id IS NULL OR sector_id IS NULL "
                "OR indicator_id IS NULL OR freq_code IS NULL"))
        add("Дубли (series_id, period_start)", 0,
            one("SELECT count(*) FROM (SELECT so.series_id, o.period_start FROM series_observation so "
                "JOIN observation o ON o.observation_id = so.observation_id "
                "GROUP BY 1, 2 HAVING count(*) > 1) d"))
        add("Дубли ряда (страна, сектор, показатель, частота)", 0,
            one("SELECT count(*) FROM (SELECT 1 FROM series GROUP BY country_id, sector_id, "
                "indicator_id, freq_code HAVING count(*) > 1) d"))
        add("Наблюдения без связи с рядом", 0,
            one("SELECT count(*) FROM observation o WHERE NOT EXISTS "
                "(SELECT 1 FROM series_observation so WHERE so.observation_id = o.observation_id)"))
        add("Ряды без наблюдений", 0,
            one("SELECT count(*) FROM series s WHERE NOT EXISTS "
                "(SELECT 1 FROM series_observation so WHERE so.series_id = s.series_id)"))

        first, last = conn.execute("SELECT min(period_start), max(period_start) FROM observation").fetchone()
        add("Первый период", ref["period_min"], first)
        add("Последний период", ref["period_max"], last)

        per_country = dict(conn.execute(
            "SELECT c.country_name, count(*) FROM series_observation so "
            "JOIN series s ON s.series_id = so.series_id "
            "JOIN country c ON c.country_id = s.country_id GROUP BY 1").fetchall())
        add("Расхождений по странам", 0, _mismatches(per_country, ref["per_country"]))

        per_sector = dict(conn.execute(
            "SELECT sec.sector_name, count(*) FROM series_observation so "
            "JOIN series s ON s.series_id = so.series_id "
            "JOIN sector sec ON sec.sector_id = s.sector_id GROUP BY 1").fetchall())
        add("Расхождений по секторам", 0, _mismatches(per_sector, ref["per_sector"]))

        per_year = dict(conn.execute(
            "SELECT EXTRACT(YEAR FROM period_start)::int, count(*) FROM observation GROUP BY 1").fetchall())
        add("Расхождений по годам", 0, _mismatches(per_year, ref["per_year"]))
    return pd.DataFrame(rows)


def add_observations(rows, user="fsi_loader"):
    try:
        with connect(user) as conn:
            with conn.transaction():
                for series_id, period, value in rows:
                    observation_id = conn.execute(
                        "INSERT INTO observation (period_start, obs_value) VALUES (%s, %s) "
                        "RETURNING observation_id", (period, value)).fetchone()[0]
                    conn.execute("INSERT INTO series_observation (series_id, observation_id) "
                                 "VALUES (%s, %s)", (series_id, observation_id))
        return {"status": "committed", "error": None, "constraint": None}
    except psycopg.errors.CheckViolation as exc:
        return {"status": "rolled back", "error": "CheckViolation", "constraint": exc.diag.constraint_name}
    except psycopg.errors.ForeignKeyViolation as exc:
        return {"status": "rolled back", "error": "ForeignKeyViolation", "constraint": exc.diag.constraint_name}
    except psycopg.Error as exc:
        return {"status": "rolled back", "error": type(exc).__name__, "constraint": str(exc).splitlines()[0]}


def refresh_matview(name="mv_financial_stability_dashboard", concurrently=False, user="postgres"):
    mode = "CONCURRENTLY " if concurrently else ""
    t0 = time.perf_counter()
    with connect(user, autocommit=True) as conn:
        conn.execute(f"REFRESH MATERIALIZED VIEW {mode}public.{name}")
    return time.perf_counter() - t0
