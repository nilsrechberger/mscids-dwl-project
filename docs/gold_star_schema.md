# Gold layer: star schema

**Status:** built in test (2026-12-04) and prod (2026-12-07), owner Joel (Terraform changes reviewed and applied by Timo). Prod weather is incomplete until the backfill ends (section 10).
**Based on:** Silver tables `istdaten`, `service_points`, `weather_hourly` (handover 01.12.2026), the proposal (RQ1–RQ4, BI1–BI5) and data checks in Athena on 03.12.2026 (section 7).

## 1. Purpose

The Gold layer is the data warehouse part of the project (report chapter 6). It turns the Silver stop events into a Kimball star schema that answers BI1–BI5 in Tableau and supports RQ1–RQ4. It lives in its own Glue database `mscids_dwl_<env>_gold`, stored as Iceberg tables (Parquet) on S3 and built with Athena SQL, like Silver.

| Question | Served by |
|---|---|
| BI1 least punctual municipalities, districts and cantons per month | `fact_punctuality_hourly` + `dim_municipality` + `dim_date` |
| BI2 delay in rain, snow and wind | `fact_punctuality_hourly` + `dim_weather` |
| BI3 punctuality by hour and weekday | `fact_punctuality_hourly` + `dim_time` + `dim_date` |
| BI4 punctuality and cancellations by mode and operator | `fact_stop_event` / `fact_punctuality_hourly` + `dim_line` |
| BI5 weekly trend | `fact_punctuality_hourly` + `dim_date` (week) |
| RQ1–RQ3 (regression, rankings, time patterns) | `fact_stop_event` (event level) |
| RQ4 data quality | share of usable delays per mode, operator and municipality (both facts) |

## 2. Overview

```mermaid
erDiagram
    dim_date ||--o{ fact_stop_event : date_sk
    dim_time ||--o{ fact_stop_event : time_sk
    dim_stop ||--o{ fact_stop_event : stop_sk
    dim_municipality ||--o{ fact_stop_event : municipality_sk
    dim_line ||--o{ fact_stop_event : line_sk
    dim_weather ||--o{ fact_stop_event : weather_sk
    dim_municipality ||--o{ dim_stop : municipality_sk
    dim_date ||--o{ fact_punctuality_hourly : date_sk
    dim_time ||--o{ fact_punctuality_hourly : time_sk
    dim_municipality ||--o{ fact_punctuality_hourly : municipality_sk
    dim_operator_mode ||--o{ fact_punctuality_hourly : operator_mode_sk
    dim_weather ||--o{ fact_punctuality_hourly : weather_sk
```

Two fact tables share the same conformed dimensions:

- `fact_stop_event`: transactional fact, one row per stop of a trip (same grain as Silver, ~2.5 million rows per weekday, ~1.16 billion in total). Used for the statistical analyses.
- `fact_punctuality_hourly`: aggregated fact (data mart), one row per date × hour × municipality × operator/mode × weather hour (331,251 rows for 5 test days, ~34 million in total). Used by the Tableau dashboards. It references the shrunken dimension `dim_operator_mode` instead of `dim_line`.

## 3. Fact tables

### 3.1 `fact_stop_event`

**Grain:** one stop of one trip on one operating day (one row of `silver.istdaten`).

| Column | Type | Description |
|---|---|---|
| `date_sk` | int | FK `dim_date` (operating date, `yyyymmdd`) |
| `time_sk` | int | FK `dim_time`: hour of `scheduled_arrival`, else `scheduled_departure` (first stops have no arrival); `-1` if both are missing |
| `stop_sk` | bigint | FK `dim_stop` |
| `municipality_sk` | bigint | FK `dim_municipality`, current municipality of the stop (section 4.3); `-1` = abroad / unknown |
| `line_sk` | bigint | FK `dim_line` |
| `weather_sk` | bigint | FK `dim_weather`, weather of the municipality in that hour; `-1` = no weather (abroad, no time, repeated DST hour) |
| `trip_id` | string | degenerate dimension (cancellation rate per trip) |
| `scheduled_arrival` | timestamp | Swiss local time |
| `arrival_delay_seconds` | int | measure, only meaningful if `is_usable_arrival` |
| `departure_delay_seconds` | int | measure, only meaningful if `is_usable_departure` |
| `is_usable_arrival` | boolean | from `arrival_usable_for_real_delay` (status `REAL`, valid) |
| `is_usable_departure` | boolean | from `departure_usable_for_real_delay` |
| `is_punctual_arrival` | boolean | usable, not a pass-through and `arrival_delay_seconds < 180` (SBB definition) |
| `is_cancelled` | boolean | this stop is cancelled (trips can be cancelled completely or only partly) |
| `is_additional_trip` | boolean | extra trip not in the timetable |
| `is_pass_through` | boolean | vehicle passes without stopping; excluded from all KPIs |
| `operating_date` | date | partition column |
| `source_run_id` | string | lineage to the raw run |

Partitioned by `day(operating_date)`.

**Built:** `sql/gold/fact_stop_event.sql`, in test since 2026-12-04 (11,650,951 rows for 2026-11-20..24, equal to Silver; 84.8 % punctual).

### 3.2 `fact_punctuality_hourly` (aggregate)

**Grain:** operating date × hour × municipality × operator/mode × weather hour. Built from `fact_stop_event`, without pass-through stops. The weather key is part of the grain because trips after midnight can fall into another weather hour.

| Column | Type | Description |
|---|---|---|
| `date_sk`, `time_sk`, `municipality_sk`, `weather_sk` | | FKs as above |
| `operator_mode_sk` | bigint | FK `dim_operator_mode` (4.7) |
| `stop_events` | bigint | all stop events |
| `usable_arrivals` | bigint | events with a usable arrival delay |
| `punctual_arrivals` | bigint | usable and < 180 s |
| `sum_arrival_delay_seconds` | bigint | sum over usable arrivals |
| `sum_positive_delay_seconds` | bigint | sum of `greatest(delay, 0)` over usable arrivals (decision D3) |
| `cancelled_events` | bigint | cancelled stops |
| `operating_date` | date | partition column |

Only additive measures are stored, so Tableau can roll up to day, week, month, district or canton without averaging averages:

- punctuality rate = `punctual_arrivals / usable_arrivals`
- average delay = `sum_arrival_delay_seconds / usable_arrivals`
- cancellation rate (per stop) = `cancelled_events / stop_events`
- **share of usable delays** = `usable_arrivals / stop_events`, shown next to every KPI so that thin data is visible (RQ4)

Per line the table would have about 1.0 M rows per 5 days (~106 M in total), because `line_id` is the train number for trains; therefore the grain is operator/mode (decision D5). Per-line analyses use `fact_stop_event` in Athena.

**Built:** `sql/gold/fact_punctuality_hourly.sql`, in test since 2026-12-04 (331,251 rows, 35.2 events per row, totals equal to `fact_stop_event`).

## 4. Dimensions

### 4.1 `dim_date`
One row per calendar day from 2025-08-01 to 2027-12-31.

`date_sk` (int, `yyyymmdd`), `calendar_date`, `day_of_week` (1 = Monday), `day_name`, `is_weekend`, `iso_week`, `iso_year` (year of the ISO week, e.g. 2025-12-29 is week 1 of 2026), `month`, `month_name`, `quarter`, `year`, `timetable_period`, `is_dst_change_day`.

**Built:** `sql/gold/dim_date.sql`, in test since 2026-12-04 (883 rows).

**Hierarchies:** day → ISO week; day → month → quarter → year; day → `timetable_period`.

`timetable_period` (from the handover, timetable changes overlap weather effects):

| Value | From | To |
|---|---|---|
| `FP2025` | 2025-08-01 (data start) | 2025-12-13 |
| `FP2026` | 2025-12-14 | 2026-12-12 |
| `FP2027` | 2026-12-13 | – |

### 4.2 `dim_time`
24 rows, one per hour, plus the unknown member `-1`. `time_sk` (0–23), `hour`, `hour_label` (e.g. `07:00–07:59`), `daypart` (`night` 0–5, `morning_rush` 6–8, `day` 9–15, `evening_rush` 16–18, `evening` 19–23), `is_rush_hour` (proposal RQ3 KR2: the hours starting at 6, 7, 8 and 16, 17, 18).

**Built:** `sql/gold/dim_time.sql`, in test since 2026-12-04 (25 rows).

### 4.3 `dim_municipality`
One row per Swiss municipality of the BFS snapshot 2026-01-01, plus the unknown member.

`municipality_sk`, `gdenr`, `municipality_name`, `district_number`, `district_name`, `canton_abbreviation`, `has_weather_point`, `has_stop`.

**Hierarchy:** municipality → district → canton (2,110 municipalities, 144 districts, 26 cantons). District and canton come from the BFS register that the `municipality` loader already stores in raw (sheet `Daten`: `Kanton`, `Bezirks-nummer`, `Bezirksname`, `BFS Gde-nummer`, `Gemeindename`); see section 9. Cantons without districts appear with one canton-wide district (e.g. `900 Kt. Zug`), so the hierarchy has no gaps.

**Constant territory (municipalities as of 2026):** every stop is assigned to its *current* municipality, i.e. the `municipality_gdenr` of its latest atlas version (`is_latest_version`), not the version valid on the operating day. This keeps time series per municipality comparable across mergers (e.g. Moutier, Fétigny, Villnachern in 2025 data) and matches the weather points (`points-v1`, also 2026). This deviates from the join rule in the handover and is documented as a decision in the report.

**Unknown member:** `municipality_sk = -1`, name `Abroad / unknown`. It covers stops abroad (~1 % of usable arrivals) and places with a BFS-like number outside the Swiss register: Liechtenstein (7001–7011), Büsingen (7101) and Campione d'Italia (7301). Trips outside Switzerland are out of scope (proposal).

**Built:** `sql/gold/dim_municipality.sql` with the reference table `ref_municipality_districts` (CSV `reference/municipality_districts/districts-v1.csv`, made with `scripts/build_municipality_districts.py`), in test since 2026-12-04 (2,111 rows; 2,071 with weather point, 2,048 with stop; every stop and weather point finds its municipality).

### 4.4 `dim_stop`
One row per stop number (first 7 digits of the BPUIC) that occurs in the Ist-Daten, with the attributes of its latest atlas version (type 1), plus the unknown member `-1`.

`stop_sk`, `stop_number` (natural key), `stop_name`, `municipality_sk`, `gdenr`, `municipality_name`, `canton_abbreviation`, `locality_name`, `means_of_transport`, `wgs84_east`, `wgs84_north`, `is_abroad`, `in_service_points`.

Driven by the Ist-Daten, so every stop event finds its stop; stops without an atlas entry keep the Ist-Daten name. `municipality_sk` is `-1` for BFS numbers outside 1–6999 (Liechtenstein, Büsingen, Campione) and for stops without a BFS number. Because of the constant-territory rule (4.3), the current version is enough; a type 2 history from the atlas validity periods is possible later.

**Built:** `sql/gold/dim_stop.sql`, in test since 2026-12-04 (23,850 rows, 1,044 abroad, 2,048 Swiss municipalities).

### 4.5 `dim_line`
One row per operator × line × raw product.

`line_sk`, `operator_id`, `operator_abbreviation`, `operator_name`, `line_id`, `line_text`, `product_raw` (as delivered), `mode` (standardised).

Natural key: `operator_id` × `line_id` × `line_text` × `product_raw`. `line_id` is very fine for trains (about one id per train number), so trains are grouped by `line_text` or `mode`.

**Built:** `sql/gold/dim_line.sql`, in test since 2026-12-04 (20,184 rows).

**Hierarchy:** mode → operator → line.

**Standardisation of `mode`** (all values 2025-08-01 to 2026-12-02):

| `product_raw` | Events | `mode` |
|---|---|---|
| `Bus` | 922 M | Bus |
| `BUS` | 31 M | Bus (mainly VBSG, Busland AG, Regiobus Gossau, VB Herisau, BOGG, BBA) |
| `Bua` | 6,767 | Bus (source typo, only 2026-01-13) |
| `Tram` | 116 M | Tram |
| `Zug` | 87 M | Train |
| `Metro` | 2.1 M | Metro |
| `Zahnradbahn` | 0.8 M | Rack railway |
| `Schiff` | 0.4 M | Boat |
| empty | 7,237 | Unknown (mostly rail operators) |

### 4.6 `dim_weather`
One row per weather point (BFS municipality) and hour, from `silver.weather_hourly`. Weather is modelled as a dimension of the stop event: every event points to the weather of its municipality in the hour of its scheduled arrival (or departure).

`weather_sk` (hash of `gdenr` and the UTC hour, the only unique hour), `gdenr`, `municipality_sk`, `observation_time` (local), `observation_date`, `observation_time_utc`, `temperature_2m_c`, `precipitation_mm`, `rain_mm`, `snowfall_cm`, `wind_speed_10m_kmh`, `weather_code`, `is_repeated_local_hour` (both rows of the repeated October hour; the fact skips them), plus derived categories:

| Column | Rule | Share of hours (data so far) |
|---|---|---|
| `precipitation_class` | `dry` < 0.1 mm, `light` 0.1–< 1 mm, `rain` ≥ 1 mm (proposal RQ1 KR1) | any precipitation 22.4 %, ≥ 1 mm 5.4 % |
| `is_snow` | `snowfall_cm > 0` | 3.3 % |
| `is_frost` | `temperature_2m_c < 0` (proposal RQ1 KR2) | 15.5 % |
| `wind_class` | `calm` < 10 km/h, `moderate` 10–< 20, `windy` ≥ 20 (mean wind; p50 4.6, p90 13.0, p99 25.0, max 45.9 km/h) | windy ≈ 2–3 % |
| `weather_group` | readable label from the WMO code (clear, cloudy, fog, drizzle, rain, snow, thunderstorm) | |

Snow and frost shares are too low so far because January–March 2026 is still missing in the backfill (complete around 2026-12-11); check the thresholds again afterwards.

**Unknown member:** `weather_sk = -1`.

**Built:** `sql/gold/dim_weather.sql`, in test since 2026-12-04 (546,745 rows).

### 4.7 `dim_operator_mode`
Shrunken (rolled-up) version of `dim_line` for the aggregate fact: one row per operator × standardised mode, plus the unknown member `-1`.

`operator_mode_sk` (hash of `operator_id` and `mode`), `operator_id`, `operator_abbreviation`, `operator_name`, `mode`.

**Hierarchy:** mode → operator.

**Built:** `sql/gold/dim_operator_mode.sql`, in test since 2026-12-04 (157 rows, 152 operators incl. `-1`).

## 5. Keys

- `date_sk` is the date as `yyyymmdd` (the usual exception for date dimensions), `time_sk` the hour.
- All other surrogate keys are **deterministic hashes of the natural key**, e.g. `from_big_endian_64(xxhash64(to_utf8(cast(gdenr AS varchar))))` for `municipality_sk`. Athena has no auto-increment, and hashes stay identical when a dimension is rebuilt, so the facts never need to be reloaded because a key changed.
- `-1` is reserved for unknown members in every dimension, so the fact never has NULL foreign keys.

## 6. Load strategy

Same pattern as Silver: SQL templates, idempotent, rebuildable.

| Table | Load | When |
|---|---|---|
| `dim_date`, `dim_time` | full, generated once (`sequence`) | once |
| `dim_municipality` | full rebuild | when the BFS reference changes |
| `dim_stop` | full rebuild | after the weekly `service_points` load |
| `dim_line` | full rebuild from Silver (keys are hashes of the natural key, so they stay stable) | daily |
| `dim_weather` | incremental per day: `DELETE` + `INSERT` for the day | daily, after `silver-weather` |
| `fact_stop_event` | **incremental per operating day**: `DELETE` + `INSERT` for the day | daily, after `silver-istdaten` |
| `dim_operator_mode` | full rebuild from `dim_line` | daily, after `dim_line` |
| `fact_punctuality_hourly` | incremental per day from `fact_stop_event` | daily, after the fact |

Initial load: run the daily statements once for every day since 2025-08-01 (in month batches to keep each query small).

**Implementation path:** start with the SQL as Athena statements (CTAS / `INSERT`) in `sql/gold/`, run manually in the test workgroup; then move them into the Lambda and a `gold` state machine like Silver (handover section 6).

## 7. Data quality rules and findings

Checks run in Athena (prod, Silver) on 2026-12-03.

| Topic | Finding | Rule in Gold |
|---|---|---|
| Usable delays | 88–89 % of arrivals per day; by mode: Bus 89 %, Tram 91 %, Metro 86 %, Train 78 %, Rack railway 45 %, Boat 32 % | Delay measures only from `*_usable_for_real_delay = true`; share of usable delays stored with every KPI |
| Operators with thin data | Busland AG 2 %, VB Herisau 28 %, Regiobus Gossau 33 %, VBSG 46 % usable | Municipality rankings only with ≥ 500 usable arrivals (proposal RQ2 KR1); report as limitation (RQ4) |
| Product spelling | `Bus`, `BUS`, `Bua`, empty | Standardised in `dim_line.mode` (4.5) |
| Punctuality | SBB definition | `delay < 180 s` at arrival; early arrivals count as punctual; first stops (no arrival) not counted |
| Early arrivals | Rack railway −58.7 s on average in one week | Report average delay raw and with early arrivals set to 0 (D3) |
| Cancellations | Week 2026-11-01..07: 1.2 % of trips affected, 0.64 % fully and 0.54 % partly cancelled; 0.67 % of stops | Cancellation flag per stop; rate per stop for municipalities, rate per trip via `trip_id` for operators |
| Missing times | ~6 % of events without arrival (first stops), ~6 % without departure (last stops), 1 of 2.6 M without any time | Hour from arrival, else departure; `-1` if none |
| Pass-through | 108 events on 2026-11-24 | Kept with `is_pass_through`, excluded from KPIs |
| Abroad and enclaves | ~1 % of usable arrivals; Liechtenstein, Büsingen, Campione without weather point | `municipality_sk = -1`, excluded from rankings, kept in totals |
| Municipality mergers | Moutier (now 6831, JU), Fétigny, Ménières, Ulmiz, Villnachern in 2025 data | Constant territory 2026 (4.3) |
| Municipalities without weather point | Cama (3831) and Busswil bei Melchnau (325) exist in the BFS register 2026 but not in the weather points `points-v1`; 1,544 events in the 5 test days (0.01 %) | `weather_sk = -1`; accepted and reported as limitation |
| DST | The repeated hour 02:00 on the last Sunday of October maps to two weather rows | Weather join excluded for that hour (`weather_sk = -1`) |
| Timetable changes | 2025-12-14 and 2026-12-13 | Compare within one `timetable_period` |
| Share abroad | 7.8 % (2025-08), 8.6 % (2025-09), 4.9 % (2025-10), then 2.2 % from 2025-11. Correction 2026-12-07: the excess in 2025-08..10 is not the scope of the monthly archives but the SLOID in the BPUIC field (next row) | National and municipality KPIs always without abroad (`municipality_sk <> -1`) |
| SLOID in the BPUIC field | TL, MBC and VMCV (and a few Bernmobil stops) deliver `ch:1:sloid:<n>` instead of the BPUIC, 2025-08 to mid 2025-10, about 10.7 M events. The first 7 characters (`ch:1:sl`) put all of them on one "stop" abroad, and different stops of a trip looked like duplicates | Fixed in `dim_stop` and `fact_stop_event` (2026-12-07): stop number `85` + number with 5 digits, matches the atlas for 99.99 % of these events; applied with the next full rebuild |
| Duplicate stop events | About 0.8 M stop events repeated completely (same day, trip, stop, line, scheduled times, delays), almost all Transports Publics Genevois, from the source | Loaded once in `fact_stop_event` (fix 2026-12-07); copies with different measured delays are kept and reported in RQ4 |

## 8. Decisions

| # | Decision | Status |
|---|---|---|
| D1 | Data warehouse technology | Athena + Iceberg (lakehouse); justify the change from RDS PostgreSQL (proposal) in the report |
| D2 | Wind gusts in RQ1 | Decided: no gusts. RQ1 KR2 is rephrased to mean wind speed (see below) |
| D3 | Early arrivals in average delay | Decided: report both, raw average and average with early arrivals set to 0 (`sum_positive_delay_seconds`) |
| D4 | RQ4 KR2 (GTFS-RT vs. transport.opendata.ch) | Decided: redefined as a quality measure on the Ist-Daten (see below); the legacy loaders `gtfs_rt` and `transport` are no longer needed for the analysis |
| D5 | Grain of the aggregate | Decided 2026-12-04: date × hour × municipality × operator/mode × weather hour (~34 M rows in total) with the shrunken dimension `dim_operator_mode`; per line would be ~106 M rows |
| D6 | Tableau connection | Decided: Tableau Desktop (student licence) with an **extract** from the Gold tables via the Athena connector (JDBC driver). Reasons: stable demo in the final presentation (no Athena queue, works offline), fast filters, no Athena cost per click. Tableau Public cannot connect to Athena ; from 2026-12-08 the extract reads two smaller marts (`sql/gold/fact_tableau_marts.sql`): `fact_punctuality_daily` (date × municipality × operator/mode, 1.85 M rows) and `fact_punctuality_hour_weather` (date × hour × operator/mode × weather classes, Swiss stops, 2.12 M rows). The full `fact_punctuality_hourly` (32.5 M rows) plus `dim_weather` (19 M rows) took about an hour over JDBC, longer than the temporary SSO keys last |
| D7 | Municipality assignment | Decided: constant territory 2026 via the latest atlas version (4.3); inform Timo |
| D8 | District level | Decided: included (4.3) |

### Changes to the research questions (proposal → report)

**RQ1 KR2** (D2)
- Proposal: regression of hourly average delay per municipality on precipitation, **wind gusts** and frost (< 0 °C), controlled for hour, weekday and transport mode.
- New: regression of hourly average delay per municipality on precipitation, **mean wind speed at 10 m** and frost (< 0 °C), controlled for hour, weekday and transport mode.
- Reason: the weather source in Silver delivers mean wind speed only; adding gusts would mean reloading the whole weather history.

**RQ4** (D4)
- Question: "How reliable is the actual data once all sources are combined?" (instead of "live data").
- KR1 unchanged: ≥ 95 % of stops assigned to a municipality (reached: 99.99 %).
- **KR2 new:** share of arrivals with a usable, measured delay (`arrival_usable_for_real_delay`) ≥ 85 % overall, reported per mode, operator and municipality, and no duplicate stop events (same operating day, trip and stop). Replaces the comparison of GTFS-RT with transport.opendata.ch, because the project now uses the official Ist-Daten instead of the live feed.
- KR3 unchanged: ≥ 95 % of scheduled pipeline runs succeed (from the Step Functions history).

## 9. Open points

- **O1 District reference (done 2026-12-04):** the BFS register from `raw/municipality/` is converted with `scripts/build_municipality_districts.py` into `reference/municipality_districts/districts-v1.csv` (test; prod follows with the prod build) and read by the external table `ref_municipality_districts` in the Gold database.
- **O2 Gold database:** `mscids_dwl_<env>_gold` and the S3 prefix `gold/` must be added in Terraform (`infra/`), like `infra/silver.tf`; Timo reviews and applies.
- **O3 Data from 2027:** after the municipality mergers of 2027-01-01, the latest atlas versions will carry new BFS numbers without weather point; only relevant if data after 2026-12-31 is analysed (`gdenr_mapping`, handover section 5).

## 10. Prod build (2026-12-07)

Built with the statements of `sql/gold/` (database `mscids_dwl_prod_gold`, workgroup `mscids-dwl-prod`); the reference CSV is in `reference/municipality_districts/` of the prod bucket.

| Table | Rows |
|---|---|
| `dim_date` | 883 |
| `dim_time` | 25 |
| `dim_line` | 57,377 |
| `dim_operator_mode` | 227 |
| `dim_stop` | 25,761 (1,483 abroad, 2,055 Swiss municipalities) |
| `dim_weather` | 17,396,400 (2,071 points) |
| `dim_municipality` | 2,111 (2,071 with weather point, 2,055 with stop) |
| `fact_stop_event` | 1,169,676,412 events excl. pass-through; 2025-08-01 to 2026-12-06, every day once |
| `fact_punctuality_hourly` | 32,328,792 (36.2 events per row, totals equal `fact_stop_event`, 86.5 % punctual incl. abroad) |

Loaded in six date ranges (2025-08..10, 2025-11..2026-01, 2026-02..04, 2026-05..07, 2026-08..10, from 2026-11) because Athena writes at most 100 partitions per statement. One range of `fact_stop_event` scans about 21 GB and takes about 30 s.

**Weather still incomplete:** on 2026-12-07 Silver weather covers 2025-08 to 2026-06 and from 2026-11-21; July to October 2026 follow with the backfill (until about 2026-12-11). Events in these months have `weather_sk = -1` for now.

**Full rebuild 2026-12-08** (stop key fix and dedup of 2026-12-07, section 7). All dimensions except `dim_date` and `dim_time` were rebuilt, `dim_line` and `dim_operator_mode` too (`fact_punctuality_hourly` joins `dim_line`, so lines of new days must be in it), then all six ranges of both facts:

| Table | Rows after the rebuild |
|---|---|
| `dim_line` | 57,384 (606 with empty product → mode `Unknown`, 6,790 events) |
| `dim_operator_mode` | 227 |
| `dim_stop` | 25,766 (1,485 abroad, 2,055 Swiss municipalities; `ch:1:sl` gone) |
| `dim_weather` | 18,986,929 (2,071 points; Silver weather 2025-08 to 2026-07 and from 2026-11-21) |
| `dim_municipality` | 2,111 (2,071 with weather point, 2,055 with stop) |
| `fact_stop_event` | 1,171,516,379; 2025-08-01 to 2026-12-07, every day once; 0 identical duplicates (2025-08..10: 117,344 copies removed) |
| `fact_punctuality_hourly` | 32,517,167 (36.0 events per row, totals equal `fact_stop_event`, 86.5 % punctual incl. abroad) |

Share abroad is now 1.9–2.2 % in every month (before: 5–9 % in 2025-08..10). Swiss events without weather: about 0.01 % per month where Silver has weather (Cama, Busswil bei Melchnau; plus the repeated October hour and trips after midnight on the last day before a weather gap). One range of `fact_stop_event` scanned about 1.3 GB and took about 40 s.

**Second pass after the weather backfill** (done 2026-12-13, see below; plan as written on 2026-12-08):
1. `dim_weather`: `DELETE` and `INSERT` (keys are a hash of municipality and UTC hour, so existing fact rows stay valid).
2. `fact_stop_event` and `fact_punctuality_hourly` for the ranges 2026-08-01..2026-10-31 and 2026-11-01..**2026-12-07** (keep the end date, so the analysis period of RQ2–RQ4 does not change).
3. Checks as above; Swiss events without weather about 0.01 % in every month.
4. Run RQ1 (`sql/analysis/rq1_weather.sql`, `scripts/rq1_regression.py`) and refresh the Tableau extract.

**Second pass 2026-12-13.** The weather backfill finished on 2026-12-11; Silver weather covers every month from 2025-08 with 2,071 points. Steps: `dim_weather` (DELETE and INSERT), both facts for 2026-08-01..2026-10-31 and 2026-11-01..2026-12-07, and 2026-07-31 (on 2026-12-08 the last hours of this day had no weather yet: 42,293 Swiss events), then both Tableau marts.

| Table | Rows after the second pass |
|---|---|
| `dim_weather` | 24,802,297 (2,071 points, Silver weather 2025-08-01 to 2026-12-12; 8,284 repeated local hours of the two October clock changes) |
| `fact_stop_event` | 1,171,516,379 (unchanged); 1.9–2.2 % abroad, Swiss events without weather 0.013 % per month (October 0.04 %, repeated hour) |
| `fact_punctuality_hourly` | 32,535,891 (36.0 events per row, totals equal `fact_stop_event`, 86.5 % punctual incl. abroad) |
| `fact_punctuality_daily` | 1,850,268 (totals equal `fact_punctuality_hourly`) |
| `fact_punctuality_hour_weather` | 2,115,757, of which 2,096,796 with weather (Swiss totals equal `fact_punctuality_hourly`) |

**Not yet automated:** new days are not loaded into Gold automatically. Until a Gold state machine exists (handover section 6), reload the latest range before an analysis.
