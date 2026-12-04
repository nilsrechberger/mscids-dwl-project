-- Gold aggregate fact fact_punctuality_hourly (data mart for Tableau): one row
-- per operating date x hour x municipality x operator/mode x weather hour,
-- built from fact_stop_event without pass-through stops.
-- Design: docs/gold_star_schema.md, section 3.2.
--
-- Written for the test environment (workgroup mscids-dwl-test). For prod,
-- replace "test" with "prod" in the database names and the bucket, and run in
-- the workgroup mscids-dwl-prod. Run each statement on its own.
-- fact_stop_event, dim_line and dim_operator_mode must be built first.
--
-- Grain decision (D5, 2026-12-04): per line would be about 1.0 M rows per 5
-- days (about 106 M in total, because line_id is the train number for
-- trains); per operator and mode it is 331,251 rows for 5 days (about 34 M
-- in total), small enough for a Tableau extract (D6). Per-line analyses use
-- fact_stop_event in Athena.
--
-- Only additive measures are stored, so Tableau can roll up without
-- averaging averages:
--   punctuality rate   = punctual_arrivals / usable_arrivals
--   average delay      = sum_arrival_delay_seconds / usable_arrivals
--   average delay >= 0 = sum_positive_delay_seconds / usable_arrivals (D3)
--   cancellation rate  = cancelled_events / stop_events
--   share usable (RQ4) = usable_arrivals / stop_events
--
-- Loading: per date range like fact_stop_event (at most about three months
-- per INSERT because of the 100-partition limit).


-- 1) Table (Iceberg, partitioned by day).
CREATE TABLE IF NOT EXISTS mscids_dwl_test_gold.fact_punctuality_hourly (
  date_sk                     int,
  time_sk                     int,
  municipality_sk             bigint,
  operator_mode_sk            bigint,
  weather_sk                  bigint,
  stop_events                 bigint,
  usable_arrivals             bigint,
  punctual_arrivals           bigint,
  sum_arrival_delay_seconds   bigint,
  sum_positive_delay_seconds  bigint,
  cancelled_events            bigint,
  operating_date              date
)
PARTITIONED BY (day(operating_date))
LOCATION 's3://mscids-dwl-data-test-807359647223/gold/fact_punctuality_hourly/'
TBLPROPERTIES (
  'table_type'        = 'ICEBERG',
  'format'            = 'parquet',
  'write_compression' = 'zstd'
);


-- 2) Reload of a date range: delete it first ...
DELETE FROM mscids_dwl_test_gold.fact_punctuality_hourly
WHERE operating_date BETWEEN DATE '2026-11-20' AND DATE '2026-11-24';


-- 3) ... and aggregate it from fact_stop_event.
INSERT INTO mscids_dwl_test_gold.fact_punctuality_hourly
SELECT f.date_sk, f.time_sk, f.municipality_sk,
       from_big_endian_64(xxhash64(to_utf8(l.operator_id || '|' || l.mode))) AS operator_mode_sk,
       f.weather_sk,
       count(*)                                                          AS stop_events,
       count_if(f.is_usable_arrival)                                     AS usable_arrivals,
       count_if(f.is_punctual_arrival)                                   AS punctual_arrivals,
       sum(IF(f.is_usable_arrival, f.arrival_delay_seconds, 0))          AS sum_arrival_delay_seconds,
       sum(IF(f.is_usable_arrival, greatest(f.arrival_delay_seconds, 0), 0)) AS sum_positive_delay_seconds,
       count_if(f.is_cancelled)                                          AS cancelled_events,
       f.operating_date
FROM mscids_dwl_test_gold.fact_stop_event f
JOIN mscids_dwl_test_gold.dim_line l ON l.line_sk = f.line_sk
WHERE f.operating_date BETWEEN DATE '2026-11-20' AND DATE '2026-11-24'
  AND NOT f.is_pass_through
GROUP BY 1, 2, 3, 4, 5, f.operating_date;


-- 4) Check: the totals equal fact_stop_event, every key is in the dimension.
--    Test 2026-12-04: 331,251 rows, 35.2 events per row, totals match,
--    0 unknown keys, 84.8 % punctual.
WITH h AS (
    SELECT count(*)                       AS agg_rows,
           sum(stop_events)               AS events,
           sum(usable_arrivals)           AS usable,
           sum(punctual_arrivals)         AS punctual,
           sum(cancelled_events)          AS cancelled,
           sum(sum_arrival_delay_seconds) AS delay_sum,
           count_if(o.operator_mode_sk IS NULL) AS unknown_keys
    FROM mscids_dwl_test_gold.fact_punctuality_hourly p
    LEFT JOIN mscids_dwl_test_gold.dim_operator_mode o ON o.operator_mode_sk = p.operator_mode_sk
),
f AS (
    SELECT count(*)                           AS events,
           count_if(is_usable_arrival)        AS usable,
           count_if(is_punctual_arrival)      AS punctual,
           count_if(is_cancelled)             AS cancelled,
           sum(IF(is_usable_arrival, arrival_delay_seconds, 0)) AS delay_sum
    FROM mscids_dwl_test_gold.fact_stop_event
    WHERE NOT is_pass_through
)
SELECT h.agg_rows,
       round(1.0 * h.events / h.agg_rows, 1)            AS events_per_row,
       h.events = f.events AND h.usable = f.usable
         AND h.punctual = f.punctual AND h.cancelled = f.cancelled
         AND h.delay_sum = f.delay_sum                  AS totals_match,
       h.unknown_keys,
       round(100.0 * h.punctual / h.usable, 1)          AS pct_punctual
FROM h CROSS JOIN f;
