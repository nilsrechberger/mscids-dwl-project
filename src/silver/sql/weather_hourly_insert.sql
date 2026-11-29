-- Flatten one raw municipality_weather run into silver.weather_hourly.
-- Every raw batch file holds the request points and the Open-Meteo responses
-- in the same order; UNNEST over both arrays pairs them by position (Athena
-- does not expand the rows of zip()), the second UNNEST walks the hourly arrays.
-- Placeholders (names in curly braces) are filled by src/silver/weather.py.
INSERT INTO {silver_db}.weather_hourly
SELECT
  CAST(p.gdenr AS integer)                  AS gdenr,
  p.gdename                                 AS municipality_name,
  CAST(p.latitude AS double)                AS latitude,
  CAST(p.longitude AS double)               AS longitude,
  r.elevation                               AS elevation_m,
  h.observation_time                          AS observation_time,
  CAST(h.observation_time AS date)            AS observation_date,
  h.temperature_2m                            AS temperature_2m_c,
  h.precipitation                             AS precipitation_mm,
  h.rain                                      AS rain_mm,
  h.snowfall                                  AS snowfall_cm,
  h.wind_speed_10m                            AS wind_speed_10m_kmh,
  h.weather_code                              AS weather_code,
  '{source_run_id}'                           AS source_run_id
FROM {raw_db}.municipality_weather w
CROSS JOIN UNNEST(w.request.points, w.response) AS z (p, r)
CROSS JOIN UNNEST(
  transform(r.hourly."time", t -> date_parse(t, '%Y-%m-%dT%H:%i')),
  r.hourly.temperature_2m,
  r.hourly.precipitation,
  r.hourly.rain,
  r.hourly.snowfall,
  r.hourly.wind_speed_10m,
  r.hourly.weather_code
) AS h (
  observation_time, temperature_2m, precipitation, rain, snowfall,
  wind_speed_10m, weather_code
)
WHERE w.dt = '{dt}'
  AND w."$path" LIKE '{source_prefix}part%.json'
  AND CAST(h.observation_time AS date)
      BETWEEN DATE '{start_date}' AND DATE '{end_date}'
