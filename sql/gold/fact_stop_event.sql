-- Gold fact fact_stop_event: one row per stop of a trip on an operating day
-- (grain of silver.istdaten), with the keys of all six dimensions.
-- Design: docs/gold_star_schema.md, section 3.1.
--
-- Written for the test environment (workgroup mscids-dwl-test, built from
-- mscids_dwl_test_silver). For prod, replace "test" with "prod" in the
-- database names and the bucket, and run in the workgroup mscids-dwl-prod.
-- Run each statement on its own. All dimensions must be built first.
--
-- Loading: per operating day or month. Athena writes at most 100 partitions
-- per INSERT, so load at most about three months per statement (adjust the
-- date range in steps 2 and 3; step 2 makes a reload of the range idempotent).
--
-- Keys:
-- - date_sk from operating_date; time_sk from the hour of the scheduled
--   arrival, else the scheduled departure (first stops), -1 without any time.
-- - stop_sk and line_sk are the same hashes as in dim_stop and dim_line. The
--   stop number is derived exactly like in dim_stop (BPUIC, or 85 + number
--   from a SLOID in the BPUIC field; fix of 2026-12-07).
-- - municipality_sk via dim_stop (current municipality, decision D7).
-- - weather_sk: weather of the municipality in the hour of the event (local
--   time); -1 abroad, without time, for the repeated October hour, and for the
--   two municipalities without weather point (Cama, Busswil bei Melchnau).
-- Duplicates: rows that repeat a stop event completely (same day, trip, stop,
-- line, scheduled times, delays and cancel flag) are loaded once (copy_no = 1).
-- In prod about 0.8 M keys, almost all Transports Publics Genevois (found in
-- RQ4, docs/analysis_results.md). Fact rows are therefore slightly fewer than
-- Silver rows. Copies that differ in the measured delay are all kept.
-- Test 2026-11-20..24 (checked 2026-12-04, before the dedup): 11,650,951 rows (= Silver),
-- 15 without hour, 245,809 abroad, 1,557 Swiss events without weather
-- (1,544 Cama/Busswil, 13 without time), 0 unknown lines, 84.8 % punctual.


-- 1) Table (Iceberg, partitioned by day like Silver).
CREATE TABLE IF NOT EXISTS mscids_dwl_test_gold.fact_stop_event (
  date_sk                  int,
  time_sk                  int,
  stop_sk                  bigint,
  municipality_sk          bigint,
  line_sk                  bigint,
  weather_sk               bigint,
  trip_id                  string,
  scheduled_arrival        timestamp,
  scheduled_departure      timestamp,
  arrival_delay_seconds    int,
  departure_delay_seconds  int,
  is_usable_arrival        boolean,
  is_usable_departure      boolean,
  is_punctual_arrival      boolean,
  is_cancelled             boolean,
  is_additional_trip       boolean,
  is_pass_through          boolean,
  operating_date           date,
  source_run_id            string
)
PARTITIONED BY (day(operating_date))
LOCATION 's3://mscids-dwl-data-test-807359647223/gold/fact_stop_event/'
TBLPROPERTIES (
  'table_type'        = 'ICEBERG',
  'format'            = 'parquet',
  'write_compression' = 'zstd'
);


-- 2) Reload of a date range: delete it first ...
DELETE FROM mscids_dwl_test_gold.fact_stop_event
WHERE operating_date BETWEEN DATE '2026-11-20' AND DATE '2026-11-24';


-- 3) ... and insert it from Silver.
INSERT INTO mscids_dwl_test_gold.fact_stop_event
WITH src AS (
    SELECT i.*,
           CASE WHEN i.stop_id_bpuic LIKE 'ch:%'
                THEN '85' || lpad(split_part(i.stop_id_bpuic, ':', 4), 5, '0')
                ELSE substr(i.stop_id_bpuic, 1, 7) END AS stop_number
    FROM mscids_dwl_test_silver.istdaten i
    WHERE i.operating_date BETWEEN DATE '2026-11-20' AND DATE '2026-11-24'
),
dedup AS (
    SELECT src.*,
           row_number() OVER (
               PARTITION BY operating_date, trip_id, stop_number, operator_id, line_id,
                            scheduled_arrival, scheduled_departure,
                            arrival_delay_seconds, departure_delay_seconds, is_cancelled
               ORDER BY source_run_id) AS copy_no
    FROM src
),
e AS (
    SELECT d.*,
           coalesce(d.scheduled_arrival, d.scheduled_departure) AS event_time,
           s.municipality_sk,
           s.gdenr
    FROM dedup d
    LEFT JOIN mscids_dwl_test_gold.dim_stop s
           ON s.stop_number = d.stop_number
    WHERE d.copy_no = 1
)
SELECT CAST(date_format(e.operating_date, '%Y%m%d') AS integer)              AS date_sk,
       coalesce(hour(e.event_time), -1)                                      AS time_sk,
       coalesce(from_big_endian_64(xxhash64(to_utf8(e.stop_number))), -1)        AS stop_sk,
       coalesce(e.municipality_sk, -1)                                       AS municipality_sk,
       from_big_endian_64(xxhash64(to_utf8(
           coalesce(e.operator_id, '') || '|' || coalesce(e.line_id, '') || '|' ||
           coalesce(e.line_text, '')   || '|' || coalesce(e.product_id, '')))) AS line_sk,
       coalesce(w.weather_sk, -1)                                            AS weather_sk,
       e.trip_id,
       e.scheduled_arrival,
       e.scheduled_departure,
       e.arrival_delay_seconds,
       e.departure_delay_seconds,
       coalesce(e.arrival_usable_for_real_delay, false)                      AS is_usable_arrival,
       coalesce(e.departure_usable_for_real_delay, false)                    AS is_usable_departure,
       coalesce(e.arrival_usable_for_real_delay, false)
         AND NOT coalesce(e.is_pass_through, false)
         AND e.arrival_delay_seconds < 180                                   AS is_punctual_arrival,
       coalesce(e.is_cancelled, false)                                       AS is_cancelled,
       coalesce(e.is_additional_trip, false)                                 AS is_additional_trip,
       coalesce(e.is_pass_through, false)                                    AS is_pass_through,
       e.operating_date,
       e.source_run_id
FROM e
LEFT JOIN mscids_dwl_test_gold.dim_weather w
       ON w.gdenr = e.gdenr
      AND w.observation_time = date_trunc('hour', e.event_time)
      AND NOT w.is_repeated_local_hour;


-- 4) Check: rows = Silver minus identical copies, few -1 keys, no stop
--    "ch:1:sl" left, all lines known, punctuality plausible.
SELECT count(*)                                         AS fact_rows,
       count_if(f.stop_sk = from_big_endian_64(xxhash64(to_utf8('ch:1:sl')))) AS sloid_stop_left,
       count_if(time_sk = -1)                           AS without_hour,
       count_if(municipality_sk = -1)                   AS abroad,
       count_if(weather_sk = -1)                        AS without_weather,
       count_if(weather_sk = -1 AND municipality_sk <> -1) AS swiss_without_weather,
       count_if(l.line_sk IS NULL)                      AS lines_not_in_dim,
       round(100.0 * count_if(is_punctual_arrival) / count_if(is_usable_arrival AND NOT is_pass_through), 1) AS pct_punctual
FROM mscids_dwl_test_gold.fact_stop_event f
LEFT JOIN mscids_dwl_test_gold.dim_line l ON l.line_sk = f.line_sk;


-- 5) Why Swiss events have no weather (expected: Cama, Busswil bei Melchnau
--    have no weather point in points-v1; events without any time).
SELECT m.has_weather_point,
       CAST(coalesce(f.scheduled_arrival, f.scheduled_departure) AS date) AS event_day,
       f.time_sk = -1                                                     AS without_hour,
       count(*)                                                           AS events,
       count(DISTINCT m.gdenr)                                            AS municipalities,
       arbitrary(m.municipality_name)                                     AS example
FROM mscids_dwl_test_gold.fact_stop_event f
JOIN mscids_dwl_test_gold.dim_municipality m ON m.municipality_sk = f.municipality_sk
WHERE f.weather_sk = -1
  AND f.municipality_sk <> -1
GROUP BY 1, 2, 3
ORDER BY events DESC;
