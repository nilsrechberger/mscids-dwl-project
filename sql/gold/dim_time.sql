-- Gold dimension dim_time: one row per hour (0-23) plus the unknown member -1
-- for stop events without any scheduled time.
-- Design: docs/gold_star_schema.md, section 4.2.
--
-- Written for the test environment (workgroup mscids-dwl-test). For prod,
-- replace "test" with "prod" in the database name and the bucket, and run in
-- the workgroup mscids-dwl-prod. Run each statement on its own.
--
-- Rush hours (proposal RQ3 KR2): 06-09 and 16-19, i.e. the hours starting at
-- 6, 7, 8 and 16, 17, 18.


-- 1) Table (Iceberg, like Silver).
CREATE TABLE IF NOT EXISTS mscids_dwl_test_gold.dim_time (
  time_sk       int,
  hour          int,
  hour_label    string,
  daypart       string,
  is_rush_hour  boolean
)
LOCATION 's3://mscids-dwl-data-test-807359647223/gold/dim_time/'
TBLPROPERTIES (
  'table_type'        = 'ICEBERG',
  'format'            = 'parquet',
  'write_compression' = 'zstd'
);


-- 2) Full rebuild: empty the table ...
DELETE FROM mscids_dwl_test_gold.dim_time;


-- 3) ... and fill it.
INSERT INTO mscids_dwl_test_gold.dim_time
SELECT h                                                          AS time_sk,
       IF(h >= 0, h)                                              AS hour,
       IF(h >= 0, lpad(CAST(h AS varchar), 2, '0') || ':00–'
                  || lpad(CAST(h AS varchar), 2, '0') || ':59',
          'unknown')                                              AS hour_label,
       CASE WHEN h < 0              THEN 'unknown'
            WHEN h BETWEEN 0 AND 5  THEN 'night'
            WHEN h BETWEEN 6 AND 8  THEN 'morning_rush'
            WHEN h BETWEEN 9 AND 15 THEN 'day'
            WHEN h BETWEEN 16 AND 18 THEN 'evening_rush'
            ELSE 'evening' END                                    AS daypart,
       h BETWEEN 6 AND 8 OR h BETWEEN 16 AND 18                   AS is_rush_hour
FROM UNNEST(sequence(-1, 23)) AS t(h);


-- 4) Check: 25 rows (-1 and 0-23), rush hours 6, 7, 8, 16, 17, 18
--    (checked 2026-12-04).
SELECT * FROM mscids_dwl_test_gold.dim_time ORDER BY time_sk;
