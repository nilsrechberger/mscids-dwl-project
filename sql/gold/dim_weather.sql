-- Gold dimension dim_weather: one row per weather point (BFS municipality)
-- and UTC hour from silver.weather_hourly, with readable categories, plus the
-- unknown member -1.
-- Design: docs/gold_star_schema.md, section 4.6.
--
-- Written for the test environment (workgroup mscids-dwl-test, built from
-- mscids_dwl_test_silver). For prod, replace "test" with "prod" in the
-- database names and the bucket, and run in the workgroup mscids-dwl-prod.
-- Run each statement on its own. In prod, fill it month by month if a full
-- run gets too large (add a WHERE on observation_date to step 3).
--
-- Notes:
-- - Key: gdenr x UTC hour, the only unique hour (the repeated local hour on
--   the last Sunday of October occurs twice in local time).
-- - is_repeated_local_hour marks both rows of that hour; the fact joins on
--   local time and skips them (weather_sk = -1).
-- - municipality_sk uses the same hash of the BFS number as dim_stop and
--   dim_municipality.
-- - Thresholds from the proposal and the checks on 2026-12-03: rain >= 1 mm
--   per hour, frost < 0 degC, wind classes < 10 / 10-20 / >= 20 km/h (mean
--   wind at 10 m: p50 4.6, p90 13.0, p99 25.0 km/h).
-- - weather_group from the WMO weather code.


-- 1) Table (Iceberg, partitioned by month like Silver).
CREATE TABLE IF NOT EXISTS mscids_dwl_test_gold.dim_weather (
  weather_sk              bigint,
  gdenr                   int,
  municipality_sk         bigint,
  observation_time        timestamp,
  observation_date        date,
  observation_time_utc    timestamp,
  temperature_2m_c        double,
  precipitation_mm        double,
  rain_mm                 double,
  snowfall_cm             double,
  wind_speed_10m_kmh      double,
  weather_code            int,
  precipitation_class     string,
  is_snow                 boolean,
  is_frost                boolean,
  wind_class              string,
  weather_group           string,
  is_repeated_local_hour  boolean
)
PARTITIONED BY (month(observation_date))
LOCATION 's3://mscids-dwl-data-test-807359647223/gold/dim_weather/'
TBLPROPERTIES (
  'table_type'        = 'ICEBERG',
  'format'            = 'parquet',
  'write_compression' = 'zstd'
);


-- 2) Full rebuild: empty the table ...
DELETE FROM mscids_dwl_test_gold.dim_weather;


-- 3) ... and fill it from Silver.
INSERT INTO mscids_dwl_test_gold.dim_weather
SELECT from_big_endian_64(xxhash64(to_utf8(
           CAST(gdenr AS varchar) || '|' || date_format(observation_time_utc, '%Y-%m-%d %H')))) AS weather_sk,
       gdenr,
       from_big_endian_64(xxhash64(to_utf8(CAST(gdenr AS varchar))))  AS municipality_sk,
       observation_time, observation_date, observation_time_utc,
       temperature_2m_c, precipitation_mm, rain_mm, snowfall_cm,
       wind_speed_10m_kmh, weather_code,
       CASE WHEN precipitation_mm IS NULL THEN 'unknown'
            WHEN precipitation_mm < 0.1   THEN 'dry'
            WHEN precipitation_mm < 1     THEN 'light'
            ELSE 'rain' END                                            AS precipitation_class,
       snowfall_cm > 0                                                 AS is_snow,
       temperature_2m_c < 0                                            AS is_frost,
       CASE WHEN wind_speed_10m_kmh IS NULL THEN 'unknown'
            WHEN wind_speed_10m_kmh < 10    THEN 'calm'
            WHEN wind_speed_10m_kmh < 20    THEN 'moderate'
            ELSE 'windy' END                                           AS wind_class,
       CASE WHEN weather_code IN (0, 1)              THEN 'clear'
            WHEN weather_code IN (2, 3)              THEN 'cloudy'
            WHEN weather_code IN (45, 48)            THEN 'fog'
            WHEN weather_code BETWEEN 51 AND 57      THEN 'drizzle'
            WHEN weather_code BETWEEN 61 AND 67
              OR weather_code BETWEEN 80 AND 82      THEN 'rain'
            WHEN weather_code BETWEEN 71 AND 77
              OR weather_code IN (85, 86)            THEN 'snow'
            WHEN weather_code BETWEEN 95 AND 99      THEN 'thunderstorm'
            ELSE 'unknown' END                                         AS weather_group,
       count(*) OVER (PARTITION BY gdenr, observation_time) > 1        AS is_repeated_local_hour
FROM mscids_dwl_test_silver.weather_hourly
UNION ALL
SELECT -1, NULL, -1, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL,
       'unknown', NULL, NULL, 'unknown', 'unknown', false;


-- 4) Check: one key per row, repeated local hours only in October.
--    Test 2026-12-04: 546,745 rows and keys, 0 repeated local hours.
SELECT count(*)                         AS rows_total,
       count(DISTINCT weather_sk)       AS distinct_keys,
       count_if(is_repeated_local_hour) AS repeated_local_hours,
       map_agg(precipitation_class, n_p) AS precipitation,
       map_agg(wind_class, n_w)          AS wind
FROM (
    SELECT weather_sk, is_repeated_local_hour, precipitation_class, wind_class,
           count(*) OVER (PARTITION BY precipitation_class) AS n_p,
           count(*) OVER (PARTITION BY wind_class)          AS n_w
    FROM mscids_dwl_test_gold.dim_weather
);
