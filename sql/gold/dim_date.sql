-- Gold dimension dim_date: one row per calendar day, 2025-08-01 to 2027-12-31.
-- Design: docs/gold_star_schema.md, section 4.1.
--
-- Written for the test environment (workgroup mscids-dwl-test). For prod,
-- replace "test" with "prod" in the database name and the bucket, and run in
-- the workgroup mscids-dwl-prod. Run each statement on its own.
--
-- Notes:
-- - Athena's sequence() needs timestamps with an interval for days; the
--   result is cast back to date so calendar_date joins with operating_date.
-- - iso_year belongs to iso_week (2025-12-29 is ISO week 1 of 2026).
-- - Timetable changes: 2025-12-14 (FP2026) and 2026-12-13 (FP2027).
-- - DST changes are the last Sunday of March and October.


-- 1) Table (Iceberg, like Silver).
CREATE TABLE IF NOT EXISTS mscids_dwl_test_gold.dim_date (
  date_sk            int,
  calendar_date      date,
  day_of_week        int,
  day_name           string,
  is_weekend         boolean,
  iso_week           int,
  iso_year           int,
  month              int,
  month_name         string,
  quarter            int,
  year               int,
  timetable_period   string,
  is_dst_change_day  boolean
)
LOCATION 's3://mscids-dwl-data-test-807359647223/gold/dim_date/'
TBLPROPERTIES (
  'table_type'        = 'ICEBERG',
  'format'            = 'parquet',
  'write_compression' = 'zstd'
);


-- 2) Full rebuild: empty the table ...
DELETE FROM mscids_dwl_test_gold.dim_date;


-- 3) ... and fill it.
INSERT INTO mscids_dwl_test_gold.dim_date
SELECT CAST(date_format(d, '%Y%m%d') AS integer)          AS date_sk,
       d                                                 AS calendar_date,
       day_of_week(d)                                    AS day_of_week,
       date_format(d, '%W')                              AS day_name,
       day_of_week(d) >= 6                               AS is_weekend,
       week_of_year(d)                                   AS iso_week,
       year_of_week(d)                                   AS iso_year,
       month(d)                                          AS month,
       date_format(d, '%M')                              AS month_name,
       quarter(d)                                        AS quarter,
       year(d)                                           AS year,
       CASE WHEN d < DATE '2025-12-14' THEN 'FP2025'
            WHEN d < DATE '2026-12-13' THEN 'FP2026'
            ELSE 'FP2027' END                            AS timetable_period,
       month(d) IN (3, 10) AND day_of_week(d) = 7
                           AND day(d) >= 25              AS is_dst_change_day
FROM (
    SELECT CAST(ts AS date) AS d
    FROM UNNEST(sequence(DATE '2025-08-01', DATE '2027-12-31', INTERVAL '1' DAY)) AS t(ts)
);


-- 4) Check: 883 rows, 2025-08-01 to 2027-12-31; DST days 2025-10-26,
--    2026-03-29, 2026-10-25, 2027-03-28, 2027-10-31 (checked 2026-12-04).
SELECT count(*)                                AS row_count,
       min(calendar_date)                      AS first_day,
       max(calendar_date)                      AS last_day,
       count(DISTINCT date_sk)                 AS distinct_keys,
       array_agg(calendar_date ORDER BY calendar_date)
         FILTER (WHERE is_dst_change_day)      AS dst_change_days
FROM mscids_dwl_test_gold.dim_date;
