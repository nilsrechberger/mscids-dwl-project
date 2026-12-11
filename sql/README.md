# SQL (Athena)

Queries on the data lake through the Glue Data Catalog and Athena. The catalog and the workgroup are Terraform resources in [`infra/catalog.tf`](../infra/catalog.tf):

| Resource | Name |
|---|---|
| Glue database (raw layer) | `mscids_dwl_<environment>_raw` |
| Raw weather table | `municipality_weather` (one JSON object per batch file: request points and Open-Meteo responses; partition `dt` via partition projection) |
| Raw Ist-Daten table | `istdaten_v2` (all columns `string`, partition `dt` via partition projection) |
| Glue database (Silver layer) | `mscids_dwl_<environment>_silver` |
| Silver weather table | `weather_hourly` (Iceberg, Parquet, partitioned by `month(observation_date)`; created by the Lambda) |
| Silver Ist-Daten table | `istdaten` (Iceberg, Parquet, partitioned by `day(operating_date)`; created by the Lambda, see below) |
| Silver stop reference | `service_points` (TSV, one row per validity period of an atlas service point, written by the `service_points` load) |
| Athena workgroup | `mscids-dwl-<environment>` (results in `s3://<bucket>/athena-results/`, expire after 30 days, at most 50 GB scanned per query) |

## Raw tables and `"$path"`

Raw tables describe the files exactly as the loaders store them. One `dt=` folder can contain more than the current data file:

- the run `manifest.json` next to `data.csv`,
- older `run=` folders when CKAN replaced a daily file,
- in the test bucket, files of the earlier permalink loader (`dt=<ingestion date>/HHMMSS.csv`).

Athena reads every file below a partition, so queries filter on the `"$path"` pseudo-column:

- `"$path" LIKE '%/run=istdaten-v2-%/data.csv'` drops manifests and permalink files (enough for exploration);
- `"$path" = 's3://<bucket>/' || <data_key from manifest.json>` selects exactly one version per day. The Silver build uses this, so every Silver partition traces back to one raw file and its MD5.

Always restrict `dt`. One day of Ist-Daten scans about 0.7 GB (about 0.004 USD), the whole 50-day CKAN window about 34 GB (about 0.17 USD). Parquet in Silver will make repeated analysis much cheaper.

## Files

- [`exploration/istdaten_v2.sql`](exploration/istdaten_v2.sql): first look at the raw data (files per day, sample rows, volume, status mix, delay distribution, punctuality by means of transport).
- [`silver/istdaten_checks.sql`](silver/istdaten_checks.sql): checks and example analyses on `silver.istdaten`, plus the Iceberg maintenance statements.
- [`silver/weather_checks.sql`](silver/weather_checks.sql): coverage, hours per day, value ranges, municipality numbers without a weather point and an example join of arrivals with the weather.
- [`silver/stop_municipality.sql`](silver/stop_municipality.sql): stop -> municipality mapping, coverage checks and an example delay aggregation per municipality.
- [`gold/`](gold): DDL, loads and checks of the Gold star schema, including the two Tableau marts in [`gold/fact_tableau_marts.sql`](gold/fact_tableau_marts.sql) (design in [`docs/gold_star_schema.md`](../docs/gold_star_schema.md)).
- [`analysis/rq2_rankings.sql`](analysis/rq2_rankings.sql): RQ2 municipality and district rankings and their stability (results in [`docs/analysis_results.md`](../docs/analysis_results.md)).
- [`analysis/rq3_time_patterns.sql`](analysis/rq3_time_patterns.sql): RQ3 punctuality by hour × weekday and mode, rush hours vs. other hours with 95 % CI (results in [`docs/analysis_results.md`](../docs/analysis_results.md)).
- [`analysis/rq1_weather.sql`](analysis/rq1_weather.sql): RQ1 weather coverage, punctuality per weather class, rainy vs. dry hours within municipalities with 95 % CI, and the export for the regression in [`scripts/rq1_regression.py`](../scripts/rq1_regression.py) (results in [`docs/analysis_results.md`](../docs/analysis_results.md)).
- [`analysis/rq4_data_quality.sql`](analysis/rq4_data_quality.sql): RQ4 assignment of stops, usable share per mode, operator and municipality, duplicates and the SLOID check (results in [`docs/analysis_results.md`](../docs/analysis_results.md)).

Tableau connection, data model and extract refresh: [`docs/tableau_setup.md`](../docs/tableau_setup.md).

## Silver Ist-Daten

`silver.istdaten` holds one row per stop event with English column names, typed values and the delay quality rules of [`scripts/delay_quality.py`](../scripts/delay_quality.py) (`delay_quality`, `*_delay_seconds`, `*_usable_for_real_delay` = valid and status `REAL`). Timestamps are Swiss local time without a time zone, as in the source. Every day is built from exactly one raw file, the newest loaded run of that day; `source_run_id` and `source_md5` link each row to it.

The statements are templates in [`src/silver/sql/`](../src/silver/sql) and run in the Lambda (`src/silver/istdaten.py`): `CREATE TABLE IF NOT EXISTS` (Iceberg), then per day `DELETE` + `INSERT ... SELECT` from the raw table with the exact `"$path"`, then a row count. A marker `silver/_state/istdaten/dt=<day>/run=<run_id>.json` records the build, so the daily run only rebuilds new or replaced days. Column names follow the spike script `scripts/normalize_istdaten_silver.py`, except `circulation_id` (`UMLAUF_ID`, called `run_id` there, which would clash with the ingestion run ID) and the added `is_pass_through`, `source_run_id` and `source_md5`.

## Stop -> municipality

`silver.service_points` comes from the atlas export `service-point-v2` (full CSV, updated daily, no key). It holds every validity period of each service point, so the newest export maps Ist-Daten of any day. Ist-Daten join on the stop number, the first 7 digits of the BPUIC (`substr(istdaten.stop_id_bpuic, 1, 7) = service_points.number`; a 9-digit BPUIC adds a 2-digit platform/edge, e.g. `859106701` = stop `8591067`) and the version valid on the operating day (`operating_date BETWEEN valid_from AND valid_to`); `is_latest_version` is the fallback for stops without a matching period. On 2026-11-24 this gives a municipality for all but 2 of 2.55 million Swiss stop events (prefix `85`); events abroad (about 1.6 %) have none. `municipality_gdenr` is the BFS number (`fsoNumber`) of that version. Records with status `REVOKED` are dropped. After municipality mergers an older version can carry a former BFS number, while the weather points use the current snapshot; check this before joining weather (query 2 in the file).

## Silver weather

`silver.weather_hourly` holds one row per weather point (BFS municipality, point snapshot `points-v1`) and hour: temperature (°C), precipitation, rain (mm), snowfall (cm), wind speed at 10 m (km/h) and the WMO weather code, plus the point's name, coordinates and elevation. `observation_time` is Swiss local time without a time zone, like the Ist-Daten, so arrivals join on `observation_time = date_trunc('hour', scheduled_arrival)` and the stop's `gdenr`; `observation_time_utc` is the unique hour. Open-Meteo writes all timestamps of a response with one fixed offset (`utc_offset_seconds`), the offset of `Europe/Berlin` at request time: a summer month loaded in winter comes with +01:00, so its local text is one hour behind Swiss summer time. The build converts the text with that offset to UTC and then to `Europe/Zurich`; a DST change day therefore has 23 or 25 local hours.

The Lambda (`src/silver/weather.py`) builds one raw run at a time: a daily run covers one day, a backfill run one month starting at `dt`. It deletes the run's rows and any rows for the same UTC hours, inserts them again from the run's batch files (`"$path" LIKE '.../run=<run_id>/part%.json'`; `UNNEST` over the points and the responses pairs them by position, a second `UNNEST` walks the hourly arrays) and checks that Silver holds exactly the raw run's rows and points (`src/silver/sql/weather_hourly_source.sql` is used for both). The marker `silver/_state/weather_hourly/run=<run_id>/manifest=<etag>.json` records the build; a run that is loaded again gets a new manifest ETag and is rebuilt. Runs are built one at a time, oldest manifest first, so where two runs cover the same hours the later load wins.
