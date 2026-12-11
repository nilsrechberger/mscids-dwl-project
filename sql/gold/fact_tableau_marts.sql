-- Gold aggregate facts for the Tableau extract (decision D6): two smaller
-- data marts built from fact_punctuality_hourly.
--
-- Why: fact_punctuality_hourly has about 32.5 M rows in prod. The Athena JDBC
-- driver delivers about 0.6 M rows per minute, so a full extract takes about
-- 55 minutes, longer than the temporary SSO keys last. No sheet needs hour and
-- municipality at the same time, so the two marts drop one of them each
-- (row counts in prod, 2026-12-08):
--   fact_punctuality_daily         date x municipality x operator/mode   1.85 M
--   fact_punctuality_hour_weather  date x hour x operator/mode x weather
--                                  classes, Swiss stops only            2.29 M
-- Together about 4.1 M rows, an extract of a few minutes.
--
-- fact_punctuality_daily keeps exactly the columns of fact_punctuality_hourly
-- (time_sk and weather_sk are -1), so the Tableau data source only needs the
-- table name changed. Used by BI1, BI4, BI5 and the control value.
-- fact_punctuality_hour_weather carries the weather classes instead of
-- weather_sk (weather_sk is per municipality and hour). Used by BI2 and BI3.
-- Both hold only additive measures; ratios are computed in Tableau.
--
-- Written for the test environment (workgroup mscids-dwl-test). For prod,
-- replace "test" with "prod" in the database names and the bucket, and run in
-- the workgroup mscids-dwl-prod. Run each statement on its own, after
-- fact_punctuality_hourly. Rebuild both marts whenever fact_punctuality_hourly
-- changes (full rebuild: DELETE, then INSERT; partitioned by month, so one
-- INSERT stays below the limit of 100 partitions).


-- 1) Daily mart (same columns as fact_punctuality_hourly).
CREATE TABLE IF NOT EXISTS mscids_dwl_test_gold.fact_punctuality_daily (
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
PARTITIONED BY (month(operating_date))
LOCATION 's3://mscids-dwl-data-test-807359647223/gold/fact_punctuality_daily/'
TBLPROPERTIES (
  'table_type'        = 'ICEBERG',
  'format'            = 'parquet',
  'write_compression' = 'zstd'
);


-- 2) Fill the daily mart.
DELETE FROM mscids_dwl_test_gold.fact_punctuality_daily;

INSERT INTO mscids_dwl_test_gold.fact_punctuality_daily
SELECT date_sk,
       -1                              AS time_sk,
       municipality_sk,
       operator_mode_sk,
       -1                              AS weather_sk,
       sum(stop_events)                AS stop_events,
       sum(usable_arrivals)            AS usable_arrivals,
       sum(punctual_arrivals)          AS punctual_arrivals,
       sum(sum_arrival_delay_seconds)  AS sum_arrival_delay_seconds,
       sum(sum_positive_delay_seconds) AS sum_positive_delay_seconds,
       sum(cancelled_events)           AS cancelled_events,
       operating_date
FROM mscids_dwl_test_gold.fact_punctuality_hourly
GROUP BY date_sk, municipality_sk, operator_mode_sk, operating_date;


-- 3) Hour x weather mart (Swiss stops only).
CREATE TABLE IF NOT EXISTS mscids_dwl_test_gold.fact_punctuality_hour_weather (
  date_sk                     int,
  time_sk                     int,
  operator_mode_sk            bigint,
  precipitation_class         string,
  wind_class                  string,
  is_frost                    boolean,
  is_snow                     boolean,
  has_weather                 boolean,
  stop_events                 bigint,
  usable_arrivals             bigint,
  punctual_arrivals           bigint,
  sum_arrival_delay_seconds   bigint,
  sum_positive_delay_seconds  bigint,
  cancelled_events            bigint,
  operating_date              date
)
PARTITIONED BY (month(operating_date))
LOCATION 's3://mscids-dwl-data-test-807359647223/gold/fact_punctuality_hour_weather/'
TBLPROPERTIES (
  'table_type'        = 'ICEBERG',
  'format'            = 'parquet',
  'write_compression' = 'zstd'
);


-- 4) Fill the hour x weather mart. Events without weather (weather_sk = -1:
--    months not yet backfilled, two municipalities without weather point,
--    the repeated October hour) are kept with has_weather = false, so BI3
--    still counts every Swiss arrival; BI2 filters has_weather = true.
DELETE FROM mscids_dwl_test_gold.fact_punctuality_hour_weather;

INSERT INTO mscids_dwl_test_gold.fact_punctuality_hour_weather
SELECT f.date_sk,
       f.time_sk,
       f.operator_mode_sk,
       w.precipitation_class,
       w.wind_class,
       w.is_frost,
       w.is_snow,
       f.weather_sk <> -1                AS has_weather,
       sum(f.stop_events)                AS stop_events,
       sum(f.usable_arrivals)            AS usable_arrivals,
       sum(f.punctual_arrivals)          AS punctual_arrivals,
       sum(f.sum_arrival_delay_seconds)  AS sum_arrival_delay_seconds,
       sum(f.sum_positive_delay_seconds) AS sum_positive_delay_seconds,
       sum(f.cancelled_events)           AS cancelled_events,
       f.operating_date
FROM mscids_dwl_test_gold.fact_punctuality_hourly f
JOIN mscids_dwl_test_gold.dim_weather w ON w.weather_sk = f.weather_sk
WHERE f.municipality_sk <> -1
GROUP BY f.date_sk, f.time_sk, f.operator_mode_sk, w.precipitation_class, w.wind_class,
         w.is_frost, w.is_snow, f.weather_sk <> -1, f.operating_date;


-- 5) Check: both marts hold the same totals as fact_punctuality_hourly
--    (the hour x weather mart only the Swiss part).
WITH h AS (
    SELECT sum(stop_events) AS events, sum(usable_arrivals) AS usable,
           sum(punctual_arrivals) AS punctual, sum(sum_arrival_delay_seconds) AS delay_sum,
           sum(IF(municipality_sk <> -1, stop_events, 0))       AS events_ch,
           sum(IF(municipality_sk <> -1, punctual_arrivals, 0)) AS punctual_ch
    FROM mscids_dwl_test_gold.fact_punctuality_hourly
),
d AS (
    SELECT count(*) AS rows_daily, sum(stop_events) AS events, sum(usable_arrivals) AS usable,
           sum(punctual_arrivals) AS punctual, sum(sum_arrival_delay_seconds) AS delay_sum
    FROM mscids_dwl_test_gold.fact_punctuality_daily
),
w AS (
    SELECT count(*) AS rows_hw, sum(stop_events) AS events, sum(punctual_arrivals) AS punctual,
           count_if(has_weather) AS rows_with_weather
    FROM mscids_dwl_test_gold.fact_punctuality_hour_weather
)
SELECT d.rows_daily,
       w.rows_hw,
       w.rows_with_weather,
       d.events = h.events AND d.usable = h.usable
         AND d.punctual = h.punctual AND d.delay_sum = h.delay_sum AS daily_totals_match,
       w.events = h.events_ch AND w.punctual = h.punctual_ch         AS hour_weather_totals_match
FROM h CROSS JOIN d CROSS JOIN w;
