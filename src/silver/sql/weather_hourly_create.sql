-- Silver weather: one row per weather point (BFS municipality) and hour.
-- Iceberg (Parquet, zstd) so the days of a raw run can be deleted and rebuilt.
-- observation_time is Swiss local time without a time zone, like the
-- Ist-Daten; observation_time_utc is the unique hour (DST days repeat or
-- skip a local hour).
-- Placeholders (names in curly braces) are filled by src/silver/weather.py.
CREATE TABLE IF NOT EXISTS {silver_db}.weather_hourly (
  gdenr               int,
  municipality_name   string,
  latitude            double,
  longitude           double,
  elevation_m         double,
  observation_time    timestamp,
  observation_date    date,
  observation_time_utc timestamp,
  temperature_2m_c    double,
  precipitation_mm    double,
  rain_mm             double,
  snowfall_cm         double,
  wind_speed_10m_kmh  double,
  weather_code        int,
  source_run_id       string
)
PARTITIONED BY (month(observation_date))
LOCATION '{silver_location}'
TBLPROPERTIES (
  'table_type' = 'ICEBERG',
  'format' = 'parquet',
  'write_compression' = 'zstd'
)
