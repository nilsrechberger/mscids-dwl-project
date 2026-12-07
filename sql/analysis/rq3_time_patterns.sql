-- RQ3: When do delays and cancellations peak: by hour, weekday and transport
-- mode?
--   KR1: punctuality rate for every hour x weekday combination (168 values)
--        and per mode (train, bus, tram, other).
--   KR2: difference in average delay between rush hours (06-09 h, 16-19 h)
--        and other hours, with 95 % confidence interval; cancellation rate
--        per mode.
-- Results and interpretation: docs/analysis_results.md, section RQ3.
--
-- Runs on the prod Gold layer (workgroup mscids-dwl-prod) and reads the
-- aggregate fact fact_punctuality_hourly. Stops abroad (municipality_sk = -1)
-- are excluded; the hour is the scheduled arrival (else departure) hour, and
-- events without any time (time_sk = -1) are excluded from the hourly views.
-- Rush hours = dim_time.is_rush_hour (hours starting at 6, 7, 8, 16, 17, 18).
-- Period 2025-08-01 to 2026-12-06. Run each statement on its own; results were
-- saved as CSV (file names in the comments).


-- 1) KR1: hour x weekday (168 rows) -> rq3_hour_weekday.csv
--    day_of_week: 1 = Monday ... 7 = Sunday.
SELECT dd.day_of_week,
       dd.day_name,
       t.hour,
       t.is_rush_hour,
       sum(f.stop_events)                                                                   AS stop_events,
       sum(f.usable_arrivals)                                                               AS usable_arrivals,
       round(100.0 * sum(f.punctual_arrivals) / nullif(sum(f.usable_arrivals), 0), 2)       AS punctuality_pct,
       round(CAST(sum(f.sum_arrival_delay_seconds) AS double) / nullif(sum(f.usable_arrivals), 0), 1)  AS avg_delay_s,
       round(CAST(sum(f.sum_positive_delay_seconds) AS double) / nullif(sum(f.usable_arrivals), 0), 1) AS avg_delay_pos_s,
       round(100.0 * sum(f.cancelled_events) / nullif(sum(f.stop_events), 0), 2)            AS cancellation_pct
FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
JOIN mscids_dwl_prod_gold.dim_date dd ON dd.date_sk = f.date_sk
JOIN mscids_dwl_prod_gold.dim_time t  ON t.time_sk  = f.time_sk
WHERE f.municipality_sk <> -1
  AND f.time_sk <> -1
GROUP BY 1, 2, 3, 4
ORDER BY 1, 3;


-- 2) KR1 + KR2: punctuality and cancellation rate per mode -> rq3_mode.csv
--    "Other" = Metro, Rack railway, Boat, Unknown (each on its own row).
SELECT CASE om.mode WHEN 'Train' THEN 'Train'
                    WHEN 'Bus'   THEN 'Bus'
                    WHEN 'Tram'  THEN 'Tram'
                    ELSE 'Other' END                                                        AS mode_group,
       om.mode,
       sum(f.stop_events)                                                                   AS stop_events,
       sum(f.usable_arrivals)                                                               AS usable_arrivals,
       round(100.0 * sum(f.punctual_arrivals) / nullif(sum(f.usable_arrivals), 0), 2)       AS punctuality_pct,
       round(CAST(sum(f.sum_arrival_delay_seconds) AS double) / nullif(sum(f.usable_arrivals), 0), 1)  AS avg_delay_s,
       round(CAST(sum(f.sum_positive_delay_seconds) AS double) / nullif(sum(f.usable_arrivals), 0), 1) AS avg_delay_pos_s,
       sum(f.cancelled_events)                                                              AS cancelled_events,
       round(100.0 * sum(f.cancelled_events) / nullif(sum(f.stop_events), 0), 2)            AS cancellation_pct,
       round(100.0 * sum(f.usable_arrivals) / nullif(sum(f.stop_events), 0), 1)             AS usable_pct
FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
JOIN mscids_dwl_prod_gold.dim_operator_mode om ON om.operator_mode_sk = f.operator_mode_sk
WHERE f.municipality_sk <> -1
GROUP BY 1, 2
ORDER BY 1, stop_events DESC;


-- 3) KR2: rush hours vs. other hours with 95 % CI -> rq3_rush_hour.csv
--    Events of one day are not independent (delays propagate), so an event-
--    level CI would be far too narrow. The unit is the operating day: per day
--    the difference "average delay in rush hours minus other hours", then the
--    mean over all days with a normal-approximation CI (mean +- 1.96 * sd / sqrt(n)).
WITH d AS (
    SELECT f.operating_date,
           dd.is_weekend,
           sum(IF(t.is_rush_hour,     f.sum_arrival_delay_seconds, 0)) AS delay_rush,
           sum(IF(t.is_rush_hour,     f.usable_arrivals,           0)) AS usable_rush,
           sum(IF(t.is_rush_hour,     f.punctual_arrivals,         0)) AS punctual_rush,
           sum(IF(NOT t.is_rush_hour, f.sum_arrival_delay_seconds, 0)) AS delay_other,
           sum(IF(NOT t.is_rush_hour, f.usable_arrivals,           0)) AS usable_other,
           sum(IF(NOT t.is_rush_hour, f.punctual_arrivals,         0)) AS punctual_other
    FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
    JOIN mscids_dwl_prod_gold.dim_date dd ON dd.date_sk = f.date_sk
    JOIN mscids_dwl_prod_gold.dim_time t  ON t.time_sk  = f.time_sk
    WHERE f.municipality_sk <> -1
      AND f.time_sk <> -1
    GROUP BY 1, 2
),
x AS (
    SELECT is_weekend,
           CAST(delay_rush  AS double) / usable_rush                         AS avg_delay_rush,
           CAST(delay_other AS double) / usable_other                        AS avg_delay_other,
           CAST(delay_rush  AS double) / usable_rush
             - CAST(delay_other AS double) / usable_other                    AS diff_delay_s,
           100.0 * punctual_rush / usable_rush
             - 100.0 * punctual_other / usable_other                         AS diff_punctuality_pp
    FROM d
    WHERE usable_rush > 0 AND usable_other > 0
)
SELECT CASE WHEN grouping(is_weekend) = 1 THEN 'all days'
            WHEN is_weekend THEN 'Sat-Sun'
            ELSE 'Mon-Fri' END                                                        AS day_type,
       count(*)                                                                       AS days,
       round(avg(avg_delay_rush), 1)                                                  AS mean_avg_delay_rush_s,
       round(avg(avg_delay_other), 1)                                                 AS mean_avg_delay_other_s,
       round(avg(diff_delay_s), 1)                                                    AS mean_diff_delay_s,
       round(avg(diff_delay_s) - 1.96 * stddev_samp(diff_delay_s) / sqrt(count(*)), 1) AS ci95_low_s,
       round(avg(diff_delay_s) + 1.96 * stddev_samp(diff_delay_s) / sqrt(count(*)), 1) AS ci95_high_s,
       round(avg(diff_punctuality_pp), 2)                                             AS mean_diff_punctuality_pp,
       round(100.0 * avg(IF(diff_delay_s > 0, 1, 0)), 1)                              AS pct_days_rush_worse
FROM x
GROUP BY GROUPING SETS ((is_weekend), ())
ORDER BY day_type;
