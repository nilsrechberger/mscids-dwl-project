-- Checks for silver.weather_hourly (database mscids_dwl_<environment>_silver).
-- The table is built by the silver-weather state machine from the raw
-- municipality_weather runs; the statements live in src/silver/sql.
-- Run each statement on its own.


-- 1) Coverage per month: points, days, rows and source runs.
--    Expect the full point snapshot (2,071 for points-v1) and every day.
SELECT date_trunc('month', observation_date) AS month,
       count(DISTINCT gdenr) AS points,
       count(DISTINCT observation_date) AS days,
       count(*) AS rows,
       count(DISTINCT source_run_id) AS source_runs
FROM weather_hourly
GROUP BY 1
ORDER BY 1;


-- 2) Hours per point and day. Normally 24; the DST days have 23 (last Sunday
--    of March) or 25 (last Sunday of October) local hours.
SELECT observation_date, hours, count(*) AS points
FROM (
    SELECT observation_date, gdenr, count(*) AS hours
    FROM weather_hourly
    WHERE observation_date BETWEEN DATE '2025-10-24' AND DATE '2025-10-28'
    GROUP BY 1, 2
)
GROUP BY 1, 2
ORDER BY 1, 2;


-- 3) Value ranges for one month (spot implausible values and gaps).
SELECT min(temperature_2m_c) AS min_temp, max(temperature_2m_c) AS max_temp,
       max(precipitation_mm) AS max_precip, max(snowfall_cm) AS max_snow,
       max(wind_speed_10m_kmh) AS max_wind,
       count_if(temperature_2m_c IS NULL) AS missing_temp,
       count_if(weather_code IS NULL) AS missing_code
FROM weather_hourly
WHERE observation_date BETWEEN DATE '2026-01-01' AND DATE '2026-01-31';


-- 4) Municipality numbers of Swiss stops without a weather point
--    (municipality mergers: atlas versions vs. the 2026 point snapshot).
--    Valid-on-date version (v) vs. newest version (l), as in the stop mapping.
WITH points AS (
    SELECT DISTINCT gdenr
    FROM weather_hourly
    WHERE observation_date = DATE '2026-11-21'
)
SELECT 'valid_on_date' AS mapping,
       count(DISTINCT v.municipality_gdenr) AS gdenrs_without_point,
       count(*) AS stop_versions
FROM service_points v
WHERE v.is_stop_point AND substr(v.number, 1, 2) = '85'
  AND v.municipality_gdenr IS NOT NULL
  AND v.valid_to >= DATE '2025-08-01'
  AND v.municipality_gdenr NOT IN (SELECT gdenr FROM points)
UNION ALL
SELECT 'latest_version',
       count(DISTINCT l.municipality_gdenr),
       count(*)
FROM service_points l
WHERE l.is_stop_point AND l.is_latest_version AND substr(l.number, 1, 2) = '85'
  AND l.municipality_gdenr IS NOT NULL
  AND l.municipality_gdenr NOT IN (SELECT gdenr FROM points);


-- 5) Example for the Gold layer: arrivals joined with the weather of the
--    stop's municipality in the scheduled hour.
SELECT w.precipitation_mm > 0 AS wet,
       count(*) AS usable_arrivals,
       round(avg(e.arrival_delay_seconds), 1) AS avg_arrival_delay_seconds
FROM istdaten e
JOIN service_points l
  ON l.number = substr(e.stop_id_bpuic, 1, 7) AND l.is_latest_version
JOIN weather_hourly w
  ON w.gdenr = l.municipality_gdenr
 AND w.observation_time = date_trunc('hour', e.scheduled_arrival)
WHERE e.operating_date = DATE '2026-11-21'
  AND w.observation_date = DATE '2026-11-21'
  AND e.arrival_usable_for_real_delay
GROUP BY 1;
