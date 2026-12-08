-- RQ1: Does bad weather make public transport less punctual, and by how much?
--   KR1: difference in average delay (seconds) between rainy hours (>= 1 mm)
--        and dry hours (< 0.1 mm), with 95 % confidence interval.
--   KR2: regression of hourly average delay per municipality on
--        precipitation, mean wind speed at 10 m (D2) and frost (< 0 degC),
--        controlled for hour, weekday and transport mode; effect sizes,
--        p-values and R2. The regression itself runs in Python
--        (scripts/rq1_regression.py) on the export of query 5.
-- Results and interpretation: docs/analysis_results.md, section RQ1.
--
-- Runs on the prod Gold layer (workgroup mscids-dwl-prod) and reads the
-- aggregate fact fact_punctuality_hourly with dim_weather. Stops abroad
-- (municipality_sk = -1), events without hour (time_sk = -1) and events
-- without weather (weather_sk = -1: two municipalities without weather point,
-- the repeated October hour, months not yet backfilled) are excluded.
-- To try it on test data, replace "prod" with "test" in the database names
-- and run in the workgroup mscids-dwl-test.
-- Run each statement on its own; results are saved as CSV (file names in the
-- comments).


-- 1) Coverage: share of usable domestic arrivals with weather, per month
--    -> rq1_weather_coverage.csv. Must be ~100 % in every month before the
--    results are final (the backfill of 2026-07..10 must be in Gold).
SELECT date_trunc('month', f.operating_date)                                         AS month,
       sum(f.usable_arrivals)                                                         AS usable_arrivals,
       round(100.0 * sum(IF(f.weather_sk <> -1, f.usable_arrivals, 0))
             / nullif(sum(f.usable_arrivals), 0), 2)                                  AS pct_with_weather
FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
WHERE f.municipality_sk <> -1
  AND f.time_sk <> -1
GROUP BY 1
ORDER BY 1;


-- 2) Descriptive: punctuality and average delay per weather class
--    -> rq1_weather_classes.csv (same figures as BI2 in Tableau).
--    Pooled over all usable arrivals; not yet a test, see 3) and 5).
WITH c AS (
    SELECT CASE WHEN grouping(w.precipitation_class) = 0 THEN 'precipitation'
                WHEN grouping(w.wind_class)          = 0 THEN 'wind'
                WHEN grouping(w.is_frost)            = 0 THEN 'frost'
                ELSE 'snow' END                                              AS variable,
           coalesce(w.precipitation_class, w.wind_class,
                    CAST(w.is_frost AS varchar), CAST(w.is_snow AS varchar)) AS class,
           sum(f.stop_events)                                                AS stop_events,
           sum(f.usable_arrivals)                                            AS usable_arrivals,
           sum(f.punctual_arrivals)                                          AS punctual_arrivals,
           sum(f.sum_arrival_delay_seconds)                                  AS delay_sum,
           sum(f.sum_positive_delay_seconds)                                 AS delay_pos_sum,
           sum(f.cancelled_events)                                           AS cancelled_events
    FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
    JOIN mscids_dwl_prod_gold.dim_weather w ON w.weather_sk = f.weather_sk
    WHERE f.municipality_sk <> -1
      AND f.time_sk <> -1
      AND f.weather_sk <> -1
    GROUP BY GROUPING SETS ((w.precipitation_class), (w.wind_class), (w.is_frost), (w.is_snow))
)
SELECT variable,
       class,
       usable_arrivals,
       round(100.0 * usable_arrivals / sum(usable_arrivals) OVER (PARTITION BY variable), 2) AS pct_of_arrivals,
       round(100.0 * punctual_arrivals / nullif(usable_arrivals, 0), 2)                     AS punctuality_pct,
       round(CAST(delay_sum AS double) / nullif(usable_arrivals, 0), 1)                     AS avg_delay_s,
       round(CAST(delay_pos_sum AS double) / nullif(usable_arrivals, 0), 1)                 AS avg_delay_pos_s,
       round(100.0 * cancelled_events / nullif(stop_events, 0), 2)                          AS cancellation_pct
FROM c
ORDER BY 1, 2;


-- 3) KR1: rainy vs. dry hours with 95 % CI -> rq1_rain_vs_dry.csv
--    Hours of one place are not independent, and rainy hours are not spread
--    evenly over the country (more in the mountains and the south). The unit
--    is therefore the municipality (per mode): per municipality the average
--    delay in rainy hours minus the average delay in dry hours, then the mean
--    over all municipalities with a normal-approximation CI
--    (mean +- 1.96 * sd / sqrt(n)). The difference is within the same place,
--    so differences between places cancel out. A municipality counts when it
--    has at least 100 usable arrivals in rainy and in dry hours.
--    The pooled difference (all arrivals together) is shown for comparison.
WITH m AS (
    SELECT f.municipality_sk,
           om.mode,
           sum(IF(w.precipitation_class = 'rain', f.sum_arrival_delay_seconds, 0)) AS delay_rain,
           sum(IF(w.precipitation_class = 'rain', f.usable_arrivals,           0)) AS usable_rain,
           sum(IF(w.precipitation_class = 'rain', f.punctual_arrivals,         0)) AS punctual_rain,
           sum(IF(w.precipitation_class = 'dry',  f.sum_arrival_delay_seconds, 0)) AS delay_dry,
           sum(IF(w.precipitation_class = 'dry',  f.usable_arrivals,           0)) AS usable_dry,
           sum(IF(w.precipitation_class = 'dry',  f.punctual_arrivals,         0)) AS punctual_dry
    FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
    JOIN mscids_dwl_prod_gold.dim_weather w        ON w.weather_sk        = f.weather_sk
    JOIN mscids_dwl_prod_gold.dim_operator_mode om ON om.operator_mode_sk = f.operator_mode_sk
    WHERE f.municipality_sk <> -1
      AND f.time_sk <> -1
      AND f.weather_sk <> -1
    GROUP BY 1, 2
),
-- per municipality and mode, and per municipality over all modes
g AS (
    SELECT municipality_sk,
           mode,
           sum(delay_rain) AS delay_rain, sum(usable_rain) AS usable_rain, sum(punctual_rain) AS punctual_rain,
           sum(delay_dry)  AS delay_dry,  sum(usable_dry)  AS usable_dry,  sum(punctual_dry)  AS punctual_dry,
           grouping(mode)  AS all_modes
    FROM m
    GROUP BY GROUPING SETS ((municipality_sk, mode), (municipality_sk))
),
x AS (
    SELECT IF(all_modes = 1, 'all modes', mode)                                 AS mode,
           usable_rain, usable_dry, delay_rain, delay_dry,
           CAST(delay_rain AS double) / usable_rain
             - CAST(delay_dry AS double) / usable_dry                          AS diff_delay_s,
           100.0 * punctual_rain / usable_rain
             - 100.0 * punctual_dry / usable_dry                               AS diff_punctuality_pp
    FROM g
    WHERE usable_rain >= 100
      AND usable_dry  >= 100
)
SELECT mode,
       count(*)                                                                        AS municipalities,
       sum(usable_rain)                                                                AS usable_arrivals_rain,
       sum(usable_dry)                                                                 AS usable_arrivals_dry,
       round(CAST(sum(delay_rain) AS double) / sum(usable_rain)
             - CAST(sum(delay_dry) AS double) / sum(usable_dry), 1)                   AS pooled_diff_delay_s,
       round(avg(diff_delay_s), 1)                                                     AS mean_diff_delay_s,
       round(avg(diff_delay_s) - 1.96 * stddev_samp(diff_delay_s) / sqrt(count(*)), 1) AS ci95_low_s,
       round(avg(diff_delay_s) + 1.96 * stddev_samp(diff_delay_s) / sqrt(count(*)), 1) AS ci95_high_s,
       round(avg(diff_punctuality_pp), 2)                                              AS mean_diff_punctuality_pp,
       round(100.0 * avg(IF(diff_delay_s > 0, 1, 0)), 1)                               AS pct_municipalities_rain_worse
FROM x
GROUP BY 1
ORDER BY CASE WHEN mode = 'all modes' THEN 0 ELSE 1 END, municipalities DESC;


-- 4) Context for KR1: how rainy hours are spread over the day.
--    -> rq1_rain_by_hour.csv. Rain at night or in the rush hour changes the
--    raw comparison; the regression in 5) controls for the hour.
SELECT t.hour,
       round(100.0 * sum(IF(w.precipitation_class = 'rain', f.usable_arrivals, 0))
             / nullif(sum(f.usable_arrivals), 0), 2)                                  AS pct_arrivals_in_rain,
       round(CAST(sum(IF(w.precipitation_class = 'rain', f.sum_arrival_delay_seconds, 0)) AS double)
             / nullif(sum(IF(w.precipitation_class = 'rain', f.usable_arrivals, 0)), 0), 1) AS avg_delay_rain_s,
       round(CAST(sum(IF(w.precipitation_class = 'dry', f.sum_arrival_delay_seconds, 0)) AS double)
             / nullif(sum(IF(w.precipitation_class = 'dry', f.usable_arrivals, 0)), 0), 1)  AS avg_delay_dry_s
FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
JOIN mscids_dwl_prod_gold.dim_weather w ON w.weather_sk = f.weather_sk
JOIN mscids_dwl_prod_gold.dim_time t    ON t.time_sk    = f.time_sk
WHERE f.municipality_sk <> -1
  AND f.time_sk <> -1
  AND f.weather_sk <> -1
GROUP BY 1
ORDER BY 1;


-- 5) KR2: export for the regression -> rq1_regression_input.csv
--    One row per operating date x hour x municipality x mode (the cell of the
--    regression): average delay of the cell, its usable arrivals (weight) and
--    the weather of the municipality in that hour.
--    In prod the full table has about 25 M cells, too many to download, so a
--    fixed 5 % sample of date x hour x municipality is taken (a hash, so the
--    same rows come back on every run; all modes of a sampled hour stay
--    together). In test (5 days) set the threshold to 1024 to take all cells.
--    Download the result CSV from the Athena console and run
--    scripts/rq1_regression.py on it.
SELECT dd.calendar_date,
       dd.day_of_week,
       t.hour,
       m.gdenr,
       m.canton_abbreviation,
       om.mode,
       sum(f.usable_arrivals)                                                         AS usable_arrivals,
       round(CAST(sum(f.sum_arrival_delay_seconds) AS double) / sum(f.usable_arrivals), 2) AS avg_delay_s,
       round(CAST(sum(f.punctual_arrivals) AS double) / sum(f.usable_arrivals), 4)    AS punctual_share,
       w.precipitation_mm,
       w.snowfall_cm,
       w.wind_speed_10m_kmh,
       w.temperature_2m_c,
       w.is_frost,
       w.precipitation_class,
       w.wind_class
FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
JOIN mscids_dwl_prod_gold.dim_date dd          ON dd.date_sk          = f.date_sk
JOIN mscids_dwl_prod_gold.dim_time t           ON t.time_sk           = f.time_sk
JOIN mscids_dwl_prod_gold.dim_municipality m   ON m.municipality_sk   = f.municipality_sk
JOIN mscids_dwl_prod_gold.dim_operator_mode om ON om.operator_mode_sk = f.operator_mode_sk
JOIN mscids_dwl_prod_gold.dim_weather w        ON w.weather_sk        = f.weather_sk
WHERE f.municipality_sk <> -1
  AND f.time_sk <> -1
  AND f.weather_sk <> -1
  AND f.usable_arrivals > 0
  AND bitwise_and(from_big_endian_64(xxhash64(to_utf8(
        CAST(f.date_sk AS varchar) || '|' || CAST(f.time_sk AS varchar) || '|'
        || CAST(f.municipality_sk AS varchar)))), 1023) < 51   -- 5 % (test: 1024)
GROUP BY dd.calendar_date, dd.day_of_week, t.hour, m.gdenr, m.canton_abbreviation, om.mode,
         w.precipitation_mm, w.snowfall_cm, w.wind_speed_10m_kmh, w.temperature_2m_c,
         w.is_frost, w.precipitation_class, w.wind_class;
