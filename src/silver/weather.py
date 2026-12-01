"""Build the Silver weather table (Iceberg) one raw weather run at a time.

A raw ``municipality_weather`` run holds hourly Open-Meteo data for every
weather point: a daily run one day (``dt=<day>``), a backfill run one calendar
month (``dt=<first day>``, ``end_date`` in the manifest). A build deletes the
run's hours from ``silver.weather_hourly`` (by run ID and by the UTC hours it
covers) and inserts them again from the run's batch files, so it can be
repeated. Open-Meteo writes all timestamps of a response with the UTC offset
valid at request time; the build converts them to UTC and then to Swiss local
time (see ``sql/weather_hourly_source.sql``). The run's manifest ETag is kept in
the marker ``silver/_state/weather_hourly/run=<run_id>/manifest=<etag>.json``;
a run that was loaded again (new manifest) is rebuilt. Runs are built one at
a time, oldest manifest first, so if two runs cover the same day the one loaded
last wins.
"""

import json
import logging
import re
from datetime import date, datetime, timezone
from typing import Any

import boto3

from src.config import config
from src.silver.athena import first_row, run_query
from src.silver.istdaten import _bucket, _database, _list_keys, render_sql
from src.storage import RUN_ID_PATTERN

logger = logging.getLogger(__name__)

RAW_PREFIX = "raw/municipality_weather/"
STATE_PREFIX = "silver/_state/weather_hourly/"
SILVER_PREFIX = "silver/weather_hourly/"
COMPLETED = "completed"

_RAW_MANIFEST = re.compile(
    r"^raw/municipality_weather/dt=(\d{4}-\d{2}-\d{2})/run=([A-Za-z0-9._-]+)"
    r"/manifest\.json$"
)
_TIMESTAMP = re.compile(r"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}(\.\d{1,6})?$")
# Columns added after the first deployment; an older table must be dropped.
REQUIRED_COLUMNS = {"observation_time_utc"}
_MARKER = re.compile(
    r"^silver/_state/weather_hourly/run=([A-Za-z0-9._-]+)/manifest=([0-9a-f-]+)\.json$"
)


def _etag(value: str) -> str:
    etag = value.strip('"')
    if not re.fullmatch(r"[0-9a-f-]+", etag):
        raise ValueError(f"Unexpected ETag {value!r}")
    return etag


def raw_runs() -> list[dict[str, Any]]:
    """Final manifests of all weather runs, oldest first."""
    runs = []
    for obj in _list_keys(RAW_PREFIX):
        match = _RAW_MANIFEST.match(obj["Key"])
        if match:
            runs.append(
                {
                    "dt": match.group(1),
                    "run_id": match.group(2),
                    "manifest_key": obj["Key"],
                    "etag": _etag(obj["ETag"]),
                    "modified": obj["LastModified"],
                }
            )
    return sorted(runs, key=lambda run: (run["modified"], run["run_id"]))


def built_runs() -> set[tuple[str, str]]:
    """(run_id, manifest ETag) pairs recorded by the build markers."""
    return {
        (match.group(1), match.group(2))
        for obj in _list_keys(STATE_PREFIX)
        if (match := _MARKER.match(obj["Key"]))
    }


def _read_manifest(key: str) -> tuple[dict[str, Any], str]:
    response = boto3.client("s3").get_object(Bucket=_bucket(), Key=key)
    manifest: dict[str, Any] = json.loads(response["Body"].read())
    return manifest, _etag(response["ETag"])


def ensure_table() -> None:
    """Create the Iceberg table if needed and check that its schema is current."""
    silver_db = _database(config.GLUE_SILVER_DATABASE, "GLUE_SILVER_DATABASE")
    run_query(
        render_sql(
            "weather_hourly_create.sql",
            {
                "silver_db": silver_db,
                "silver_location": f"s3://{_bucket()}/{SILVER_PREFIX}",
            },
        )
    )
    table = boto3.client("glue").get_table(
        DatabaseName=silver_db, Name="weather_hourly"
    )
    columns = {c["Name"] for c in table["Table"]["StorageDescriptor"]["Columns"]}
    missing = sorted(REQUIRED_COLUMNS - columns)
    if missing:
        raise RuntimeError(
            f"{silver_db}.weather_hourly misses {missing}: drop the table "
            '(DROP TABLE in Athena) and rebuild with {"force": true}'
        )


def plan_silver_weather(
    since: str | None = None,
    until: str | None = None,
    max_runs: int | None = None,
    force: bool = False,
) -> dict[str, Any]:
    """
    List the completed weather runs whose Silver data is missing or outdated

    Args:
        since: First run day (``dt``) to consider, YYYY-MM-DD
        until: Last run day (``dt``) to consider, YYYY-MM-DD
        max_runs: Build at most this many runs (oldest manifest first)
        force: Rebuild every completed run in the range

    Returns:
        dict[str, Any]: ``items`` (``{"dt", "run_id"}`` in build order),
        ``pending``, ``up_to_date`` and ``incomplete`` counts
    """
    start = date.fromisoformat(since) if since else date.min
    end = date.fromisoformat(until) if until else date.max
    if start > end:
        raise ValueError("since must not be after until")
    built = built_runs()
    in_range = [
        run for run in raw_runs() if start <= date.fromisoformat(run["dt"]) <= end
    ]
    pending, incomplete = [], 0
    for run in in_range:
        if not force and (run["run_id"], run["etag"]) in built:
            continue
        manifest, _ = _read_manifest(run["manifest_key"])
        if manifest.get("status") != COMPLETED:
            incomplete += 1
            logger.info("Skipping %s: status %s", run["run_id"], manifest.get("status"))
            continue
        pending.append({"dt": run["dt"], "run_id": run["run_id"]})
    items = pending[:max_runs] if max_runs is not None else pending
    if items:
        ensure_table()
    logger.info(
        "Silver weather: %d of %d runs to build (%d in this execution)",
        len(pending),
        len(in_range),
        len(items),
    )
    return {
        "items": items,
        "pending": len(pending),
        "up_to_date": len(in_range) - len(pending) - incomplete,
        "incomplete": incomplete,
    }


def build_run(dt: str, run_id: str) -> dict[str, Any]:
    """
    Rebuild the hours of one raw weather run in silver.weather_hourly

    Args:
        dt: The run's ``dt`` partition (first day), YYYY-MM-DD
        run_id: The run ID

    Returns:
        dict[str, Any]: UTC range, row and point counts and scanned bytes
    """
    date.fromisoformat(dt)
    if not RUN_ID_PATTERN.fullmatch(run_id):
        raise ValueError(f"Invalid run_id {run_id!r}")
    bucket = _bucket()
    raw_db = _database(config.GLUE_RAW_DATABASE, "GLUE_RAW_DATABASE")
    silver_db = _database(config.GLUE_SILVER_DATABASE, "GLUE_SILVER_DATABASE")
    run_prefix = f"{RAW_PREFIX}dt={dt}/run={run_id}/"
    manifest, etag = _read_manifest(f"{run_prefix}manifest.json")
    if manifest.get("status") != COMPLETED:
        raise RuntimeError(f"{run_id} is not completed: {manifest.get('status')}")
    start_date = date.fromisoformat(str(manifest.get("observation_date", dt)))
    end_date = date.fromisoformat(str(manifest.get("end_date") or start_date))
    if start_date.isoformat() != dt or end_date < start_date:
        raise ValueError(f"Unexpected date range in {run_id}: {start_date}..{end_date}")

    source = render_sql(
        "weather_hourly_source.sql",
        {
            "raw_db": raw_db,
            "dt": dt,
            "source_prefix": f"s3://{bucket}/{run_prefix}",
            "source_run_id": run_id,
        },
    )

    # What the raw run holds: rows, points and the UTC hours it covers.
    raw_stats = run_query(
        "SELECT count(*), count(DISTINCT gdenr), count_if(observation_time_utc IS NULL), "
        "CAST(min(observation_time_utc) AS varchar), "
        "CAST(max(observation_time_utc) AS varchar) "
        f"FROM ({source}) AS source"
    )
    values = first_row(raw_stats["query_execution_id"])
    raw_rows, raw_points, missing_times = (int(value or 0) for value in values[:3])
    first_utc, last_utc = (values + [None, None])[3:5]
    if raw_rows == 0 or missing_times or not first_utc or not last_utc:
        raise RuntimeError(
            f"{run_id}: raw run has {raw_rows} rows, {missing_times} without a time"
        )
    if not _TIMESTAMP.match(first_utc) or not _TIMESTAMP.match(last_utc):
        raise ValueError(f"{run_id}: unexpected UTC range {first_utc}..{last_utc}")

    # Drop the old markers first: a half-done rebuild then counts as not built.
    s3 = boto3.client("s3")
    for obj in _list_keys(f"{STATE_PREFIX}run={run_id}/"):
        s3.delete_object(Bucket=bucket, Key=obj["Key"])

    # Replace this run's rows and any other run's rows for the same hours, so
    # the run loaded last wins where two runs overlap.
    delete = run_query(
        f"DELETE FROM {silver_db}.weather_hourly "
        f"WHERE source_run_id = '{run_id}' OR observation_time_utc "
        f"BETWEEN TIMESTAMP '{first_utc}' AND TIMESTAMP '{last_utc}'"
    )
    insert = run_query(f"INSERT INTO {silver_db}.weather_hourly {source}")
    silver_stats = run_query(
        f"SELECT count(*), count(DISTINCT gdenr) FROM {silver_db}.weather_hourly "
        f"WHERE source_run_id = '{run_id}'"
    )
    values = first_row(silver_stats["query_execution_id"])
    rows, points = (int(value or 0) for value in (values + ["0", "0"])[:2])
    if rows != raw_rows or points != raw_points:
        raise RuntimeError(
            f"{run_id}: Silver has {rows} rows for {points} points, "
            f"raw has {raw_rows} rows for {raw_points} points"
        )

    queries = [raw_stats, delete, insert, silver_stats]
    result = {
        "run_id": run_id,
        "start_date": start_date.isoformat(),
        "end_date": end_date.isoformat(),
        "first_hour_utc": first_utc,
        "last_hour_utc": last_utc,
        "rows": rows,
        "points": points,
        "manifest_etag": etag,
        "data_scanned_bytes": sum(q["data_scanned_bytes"] for q in queries),
        "query_execution_ids": [q["query_execution_id"] for q in queries],
        "built_at": datetime.now(timezone.utc).isoformat(),
    }
    s3.put_object(
        Bucket=bucket,
        Key=f"{STATE_PREFIX}run={run_id}/manifest={etag}.json",
        Body=json.dumps(result).encode("utf-8"),
        ContentType="application/json",
    )
    logger.info("Built silver.weather_hourly from %s: %d rows", run_id, rows)
    return result
