-- Rows of silver.weather_hourly from one raw municipality_weather run.
-- Every raw batch file holds the request points and the Open-Meteo responses
-- in the same order; UNNEST over both arrays pairs them by position (Athena
-- does not expand the rows of zip()), the second UNNEST walks the hourly arrays.
--
-- Open-Meteo writes every timestamp of a response with ONE fixed offset,
-- utc_offset_seconds, which is the offset of Europe/Berlin at the time of the
-- request, not of the observed hour (a summer month loaded in winter comes
-- with +01:00). The local text is therefore turned into UTC with that offset
-- and then into real Swiss local time, so the hours match the Ist-Daten
-- (a DST change day has 23 or 25 local hours).
-- Used by src/silver/weather.py for the INSERT and the row checks.
-- Placeholders (names in curly braces) are filled by src/silver/weather.py.
WITH hourly AS (
  SELECT
    p,
    r.elevation                               AS elevation,
    r.utc_offset_seconds                      AS utc_offset_seconds,
    h.local_text,
    h.temperature_2m,
    h.precipitation,
    h.rain,
    h.snowfall,
    h.wind_speed_10m,
    h.weather_code
  FROM {raw_db}.municipality_weather w
  CROSS JOIN UNNEST(w.request.points, w.response) AS z (p, r)
  CROSS JOIN UNNEST(
    r.hourly."time",
    r.hourly.temperature_2m,
    r.hourly.precipitation,
    r.hourly.rain,
    r.hourly.snowfall,
    r.hourly.wind_speed_10m,
    r.hourly.weather_code
  ) AS h (
    local_text, temperature_2m, precipitation, rain, snowfall,
    wind_speed_10m, weather_code
  )
  WHERE w.dt = '{dt}'
    AND w."$path" LIKE '{source_prefix}part%.json'
),
timed AS (
  SELECT
    hourly.*,
    date_add(
      'second', -utc_offset_seconds,
      date_parse(local_text, '%Y-%m-%dT%H:%i')
    )                                         AS time_utc
  FROM hourly
),
zoned AS (
  SELECT
    timed.*,
    with_timezone(time_utc, 'UTC') AT TIME ZONE 'Europe/Zurich' AS time_zurich
  FROM timed
),
-- Athena casts a zoned timestamp back to UTC, so the Swiss wall-clock time is
-- built from the zone offset of that hour (+1 h in winter, +2 h in summer).
localized AS (
  SELECT
    zoned.*,
    date_add(
      'minute',
      timezone_hour(time_zurich) * 60 + timezone_minute(time_zurich),
      time_utc
    )                                         AS time_local
  FROM zoned
)
SELECT
  CAST(p.gdenr AS integer)                    AS gdenr,
  p.gdename                                   AS municipality_name,
  CAST(p.latitude AS double)                  AS latitude,
  CAST(p.longitude AS double)                 AS longitude,
  elevation                                   AS elevation_m,
  time_local                                  AS observation_time,
  CAST(time_local AS date)                    AS observation_date,
  time_utc                                    AS observation_time_utc,
  temperature_2m                              AS temperature_2m_c,
  precipitation                               AS precipitation_mm,
  rain                                        AS rain_mm,
  snowfall                                    AS snowfall_cm,
  wind_speed_10m                              AS wind_speed_10m_kmh,
  weather_code                                AS weather_code,
  '{source_run_id}'                           AS source_run_id
FROM localized
