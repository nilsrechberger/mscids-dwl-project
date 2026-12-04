-- Gold dimension dim_operator_mode: shrunken (rolled-up) version of dim_line
-- with one row per operator x standardised mode, plus the unknown member -1.
-- Used by the aggregate fact fact_punctuality_hourly.
-- Design: docs/gold_star_schema.md, section 4.7.
--
-- Written for the test environment (workgroup mscids-dwl-test). For prod,
-- replace "test" with "prod" in the database name and the bucket, and run in
-- the workgroup mscids-dwl-prod. Run each statement on its own.
-- dim_line must be built first.


-- 1) Table (Iceberg, like Silver).
CREATE TABLE IF NOT EXISTS mscids_dwl_test_gold.dim_operator_mode (
  operator_mode_sk       bigint,
  operator_id            string,
  operator_abbreviation  string,
  operator_name          string,
  mode                   string
)
LOCATION 's3://mscids-dwl-data-test-807359647223/gold/dim_operator_mode/'
TBLPROPERTIES (
  'table_type'        = 'ICEBERG',
  'format'            = 'parquet',
  'write_compression' = 'zstd'
);


-- 2) Full rebuild: empty the table ...
DELETE FROM mscids_dwl_test_gold.dim_operator_mode;


-- 3) ... and fill it from dim_line.
INSERT INTO mscids_dwl_test_gold.dim_operator_mode
SELECT from_big_endian_64(xxhash64(to_utf8(operator_id || '|' || mode))) AS operator_mode_sk,
       operator_id,
       max(operator_abbreviation) AS operator_abbreviation,
       max(operator_name)         AS operator_name,
       mode
FROM mscids_dwl_test_gold.dim_line
WHERE line_sk <> -1
GROUP BY operator_id, mode
UNION ALL
SELECT -1, '', 'unknown', 'Unknown', 'Unknown';


-- 4) Check. Test 2026-12-04: 157 rows and keys, 152 operators (incl. -1);
--    Bus 88, Train 54, Tram 7, Rack railway 5, Metro 1, Boat 1, Unknown 1.
SELECT count(*)                         AS rows_total,
       count(DISTINCT operator_mode_sk) AS distinct_keys,
       count(DISTINCT operator_id)      AS operators,
       map_agg(mode, n)                 AS per_mode
FROM (
    SELECT operator_mode_sk, operator_id, mode,
           count(*) OVER (PARTITION BY mode) AS n
    FROM mscids_dwl_test_gold.dim_operator_mode
);
