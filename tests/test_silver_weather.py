"""Tests for the Silver weather build (Athena and S3 are mocked)."""

import json
import re
from datetime import datetime, timezone
from typing import Any
from unittest.mock import MagicMock, patch

import pytest

from src.run import handler
from src.silver.istdaten import render_sql
from src.silver.weather import build_run, ensure_table, plan_silver_weather

BUCKET = "mscids-dwl-data-test-123"
DAILY = "municipality-weather-2026-11-21-points-v1"
MONTH = "municipality-weather-2025-08-01-2025-08-31-points-v1"
RERUN = "municipality-weather-2026-11-22-points-v1"
PARTIAL = "municipality-weather-2026-11-23-points-v1"


def ts(hour: int) -> datetime:
    return datetime(2026, 11, 24, hour, tzinfo=timezone.utc)


def manifest_key(dt: str, run: str, name: str = "manifest.json") -> str:
    return f"raw/municipality_weather/dt={dt}/run={run}/{name}"


RAW_OBJECTS: list[dict[str, Any]] = [
    {"Key": manifest_key("2026-11-21", DAILY), "ETag": '"aaa1"', "LastModified": ts(3)},
    {
        "Key": manifest_key("2026-11-21", DAILY, "part0000.json"),
        "ETag": '"p0"',
        "LastModified": ts(3),
    },
    {
        "Key": manifest_key("2026-11-21", DAILY, "manifest_part0000.json"),
        "ETag": '"m0"',
        "LastModified": ts(3),
    },
    # backfill month loaded before the daily run
    {"Key": manifest_key("2025-08-01", MONTH), "ETag": '"bbb2"', "LastModified": ts(1)},
    # loaded again after its build: new ETag
    {
        "Key": manifest_key("2026-11-22", RERUN),
        "ETag": '"ccc3-2"',
        "LastModified": ts(5),
    },
    {
        "Key": manifest_key("2026-11-23", PARTIAL),
        "ETag": '"ddd4"',
        "LastModified": ts(6),
    },
]
MANIFESTS: dict[str, dict[str, Any]] = {
    DAILY: {"status": "completed", "observation_date": "2026-11-21"},
    MONTH: {
        "status": "completed",
        "observation_date": "2025-08-01",
        "end_date": "2025-08-31",
    },
    RERUN: {"status": "completed", "observation_date": "2026-11-22"},
    PARTIAL: {"status": "partial", "observation_date": "2026-11-23"},
}
MARKERS: list[dict[str, Any]] = [
    {"Key": f"silver/_state/weather_hourly/run={DAILY}/manifest=aaa1.json"},
    {"Key": f"silver/_state/weather_hourly/run={RERUN}/manifest=ccc3-1.json"},
]


def s3_client() -> MagicMock:
    client = MagicMock()

    def paginate(Bucket: str, Prefix: str) -> list[dict[str, Any]]:
        objects = MARKERS if Prefix.startswith("silver/") else RAW_OBJECTS
        return [{"Contents": [o for o in objects if o["Key"].startswith(Prefix)]}]

    client.get_paginator.return_value.paginate.side_effect = paginate

    def get_object(Bucket: str, Key: str) -> dict[str, Any]:
        run = Key.split("run=")[1].split("/")[0]
        etag = next(o["ETag"] for o in RAW_OBJECTS if o["Key"] == Key)
        body = MagicMock()
        body.read.return_value = json.dumps(MANIFESTS[run]).encode()
        return {"Body": body, "ETag": etag}

    client.get_object.side_effect = get_object
    return client


@pytest.fixture
def env() -> Any:
    with patch("src.silver.istdaten.config.S3_BUCKET", BUCKET), patch(
        "src.silver.istdaten.config.GLUE_RAW_DATABASE", "mscids_dwl_test_raw"
    ), patch(
        "src.silver.istdaten.config.GLUE_SILVER_DATABASE", "mscids_dwl_test_silver"
    ):
        yield


def test_plan_lists_new_and_reloaded_runs_oldest_first(env: Any) -> None:
    with patch("src.silver.weather.boto3.client", return_value=s3_client()), patch(
        "src.silver.weather.ensure_table"
    ) as ensure:
        plan = plan_silver_weather()
        limited = plan_silver_weather(max_runs=1)
        ranged = plan_silver_weather(since="2026-11-01")
        forced = plan_silver_weather(until="2026-11-21", force=True)

    assert plan == {
        "items": [
            {"dt": "2025-08-01", "run_id": MONTH},
            {"dt": "2026-11-22", "run_id": RERUN},
        ],
        "pending": 2,
        "up_to_date": 1,
        "incomplete": 1,
    }
    assert limited["items"] == [{"dt": "2025-08-01", "run_id": MONTH}]
    assert ranged["items"] == [{"dt": "2026-11-22", "run_id": RERUN}]
    assert forced["items"] == [
        {"dt": "2025-08-01", "run_id": MONTH},
        {"dt": "2026-11-21", "run_id": DAILY},
    ]
    assert ensure.call_count == 4


def test_source_sql_converts_open_meteo_times_via_utc(env: Any) -> None:
    sql = render_sql(
        "weather_hourly_source.sql",
        {
            "raw_db": "mscids_dwl_test_raw",
            "dt": "2025-08-01",
            "source_prefix": f"s3://{BUCKET}/raw/municipality_weather/dt=2025-08-01/run={MONTH}/",
            "source_run_id": MONTH,
        },
    )

    assert "{" not in sql
    assert (
        f"LIKE 's3://{BUCKET}/raw/municipality_weather/dt=2025-08-01/run={MONTH}/part%.json'"
        in sql
    )
    assert "date_add(\n      'second', -utc_offset_seconds," in sql
    assert "AT TIME ZONE 'Europe/Zurich'" in sql
    assert "timezone_hour(time_zurich) * 60" in sql
    assert sql.index("AS observation_date") < sql.index("AS observation_time_utc")


def test_create_sql_column_order_matches_source(env: Any) -> None:
    create = render_sql(
        "weather_hourly_create.sql",
        {"silver_db": "s", "silver_location": "s3://b/silver/weather_hourly/"},
    )
    source = render_sql(
        "weather_hourly_source.sql",
        {"raw_db": "r", "dt": "2025-08-01", "source_prefix": "x", "source_run_id": "y"},
    )
    table_columns = re.findall(r"^  ([a-z0-9_]+)\s+[a-z]+,?$", create, re.MULTILINE)
    final_select = source[source.rindex("SELECT") :]
    selected = re.findall(r"AS ([a-z0-9_]+),?$", final_select, re.MULTILINE)
    assert table_columns == selected
    assert "observation_time_utc" in table_columns


def athena(rows: list[list[str]]) -> tuple[MagicMock, MagicMock]:
    counter = iter(range(100))
    queries = MagicMock(
        side_effect=lambda sql: {
            "query_execution_id": f"q{next(counter)}",
            "data_scanned_bytes": 10,
        }
    )
    results = MagicMock(side_effect=rows)
    return queries, results


def run_build(rows: list[list[str]], run: str = MONTH, dt: str = "2025-08-01") -> Any:
    client = s3_client()
    queries, results = athena(rows)
    with patch("src.silver.weather.boto3.client", return_value=client), patch(
        "src.silver.weather.run_query", queries
    ), patch("src.silver.weather.first_row", results):
        return build_run(dt, run), client, queries


RAW_AUGUST = [
    "1540824",
    "2071",
    "0",
    "2025-07-31 23:00:00.000",
    "2025-08-31 22:00:00.000",
]


def test_build_month_run_replaces_its_utc_hours(env: Any) -> None:
    result, client, queries = run_build([RAW_AUGUST, ["1540824", "2071"]])

    statements = [call.args[0] for call in queries.call_args_list]
    assert f"run={MONTH}/part%.json" in statements[0]
    assert statements[1] == (
        "DELETE FROM mscids_dwl_test_silver.weather_hourly "
        f"WHERE source_run_id = '{MONTH}' OR observation_time_utc "
        "BETWEEN TIMESTAMP '2025-07-31 23:00:00.000' "
        "AND TIMESTAMP '2025-08-31 22:00:00.000'"
    )
    assert statements[2].startswith(
        "INSERT INTO mscids_dwl_test_silver.weather_hourly WITH hourly AS"
    )
    assert statements[3].endswith(f"WHERE source_run_id = '{MONTH}'")
    assert result["rows"] == 1540824 and result["points"] == 2071
    assert result["first_hour_utc"] == "2025-07-31 23:00:00.000"
    assert result["data_scanned_bytes"] == 40
    marker = client.put_object.call_args.kwargs
    assert (
        marker["Key"] == f"silver/_state/weather_hourly/run={MONTH}/manifest=bbb2.json"
    )


def test_build_fails_when_silver_misses_rows(env: Any) -> None:
    with pytest.raises(RuntimeError, match="Silver has 1503624 rows for 2021 points"):
        run_build([RAW_AUGUST, ["1503624", "2021"]])


def test_build_fails_on_hours_without_time(env: Any) -> None:
    raw = RAW_AUGUST[:2] + ["24"] + RAW_AUGUST[3:]
    with pytest.raises(RuntimeError, match="24 without a time"):
        run_build([raw])


def test_build_rejects_incomplete_run(env: Any) -> None:
    with pytest.raises(RuntimeError, match="not completed"):
        run_build([], run=PARTIAL, dt="2026-11-23")


def test_ensure_table_rejects_old_schema(env: Any) -> None:
    glue = MagicMock()
    glue.get_table.return_value = {
        "Table": {"StorageDescriptor": {"Columns": [{"Name": "gdenr"}]}}
    }
    with patch("src.silver.weather.boto3.client", return_value=glue), patch(
        "src.silver.weather.run_query"
    ):
        with pytest.raises(RuntimeError, match="observation_time_utc"):
            ensure_table()


def test_handler_routes_silver_weather() -> None:
    with patch("src.run.plan_silver_weather", return_value={"items": []}) as plan:
        handler({"action": "plan_silver_weather", "input": {"max_runs": "2"}}, None)
    plan.assert_called_once_with(since=None, until=None, max_runs=2, force=False)
    with patch("src.run.build_silver_weather_run", return_value={}) as build:
        handler(
            {"action": "build_silver_weather", "dt": "2025-08-01", "run_id": MONTH},
            None,
        )
    build.assert_called_once_with("2025-08-01", MONTH)
    with pytest.raises(ValueError, match="needs 'dt' and 'run_id'"):
        handler({"action": "build_silver_weather", "dt": "2025-08-01"}, None)
