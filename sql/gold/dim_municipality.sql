-- Gold dimension dim_municipality: one row per Swiss municipality of the BFS
-- register snapshot 2026-01-01 (municipality -> district -> canton), plus the
-- unknown member -1 (abroad, Liechtenstein, enclaves, no BFS number).
-- Design: docs/gold_star_schema.md, section 4.3.
--
-- Written for the test environment (workgroup mscids-dwl-test). For prod,
-- replace "test" with "prod" in the database names and the buckets, and run
-- in the workgroup mscids-dwl-prod. Run each statement on its own.
-- dim_stop must be built first (has_stop).
--
-- Source of the districts: the BFS register XLSX from raw/municipality/,
-- converted with scripts/build_municipality_districts.py and uploaded once as
-- reference/municipality_districts/districts-v1.csv (2,110 municipalities,
-- 144 districts, 26 cantons; no quotes or commas in the names).
-- municipality_sk is the hash of the BFS number, computed exactly like in
-- dim_stop and dim_weather.


-- 1) Reference table on the CSV (no copy, Athena reads the file).
CREATE EXTERNAL TABLE IF NOT EXISTS mscids_dwl_test_gold.ref_municipality_districts (
  gdenr                int,
  municipality_name    string,
  district_number      int,
  district_name        string,
  canton_abbreviation  string
)
ROW FORMAT DELIMITED FIELDS TERMINATED BY ','
STORED AS TEXTFILE
LOCATION 's3://mscids-dwl-data-test-807359647223/reference/municipality_districts/'
TBLPROPERTIES ('skip.header.line.count' = '1');


-- 2) Check the reference: 2,110 / 144 / 26 / 0, Romoos -> Entlebuch -> LU.
SELECT count(*)                            AS municipalities,
       count(DISTINCT district_number)     AS districts,
       count(DISTINCT canton_abbreviation) AS cantons,
       count_if(gdenr IS NULL)             AS rows_without_gdenr,
       max_by(municipality_name || ' → ' || district_name || ' → ' || canton_abbreviation,
              gdenr = 1007)                AS romoos
FROM mscids_dwl_test_gold.ref_municipality_districts;


-- 3) Dimension table (Iceberg, like Silver).
CREATE TABLE IF NOT EXISTS mscids_dwl_test_gold.dim_municipality (
  municipality_sk       bigint,
  gdenr                 int,
  municipality_name     string,
  district_number       int,
  district_name         string,
  canton_abbreviation   string,
  has_weather_point     boolean,
  has_stop              boolean
)
LOCATION 's3://mscids-dwl-data-test-807359647223/gold/dim_municipality/'
TBLPROPERTIES (
  'table_type'        = 'ICEBERG',
  'format'            = 'parquet',
  'write_compression' = 'zstd'
);


-- 4) Full rebuild: empty the table ...
DELETE FROM mscids_dwl_test_gold.dim_municipality;


-- 5) ... and fill it.
INSERT INTO mscids_dwl_test_gold.dim_municipality
SELECT from_big_endian_64(xxhash64(to_utf8(CAST(r.gdenr AS varchar)))) AS municipality_sk,
       r.gdenr,
       r.municipality_name,
       r.district_number,
       r.district_name,
       r.canton_abbreviation,
       w.gdenr IS NOT NULL                                             AS has_weather_point,
       s.gdenr IS NOT NULL                                             AS has_stop
FROM mscids_dwl_test_gold.ref_municipality_districts r
LEFT JOIN (SELECT DISTINCT gdenr FROM mscids_dwl_test_silver.weather_hourly) w
       ON w.gdenr = r.gdenr
LEFT JOIN (SELECT DISTINCT gdenr FROM mscids_dwl_test_gold.dim_stop WHERE NOT is_abroad) s
       ON s.gdenr = r.gdenr
UNION ALL
SELECT -1, NULL, 'Abroad / unknown', NULL, 'Abroad / unknown', NULL, false, false;


-- 6) Check, including the links from dim_stop and dim_weather. Test
--    2026-12-04: 2,111 rows and keys, 2,071 with weather point, 2,048 with
--    stop, 0 stops and 0 weather points without municipality.
SELECT (SELECT count(*) FROM mscids_dwl_test_gold.dim_municipality)                       AS rows_total,
       (SELECT count(DISTINCT municipality_sk) FROM mscids_dwl_test_gold.dim_municipality) AS distinct_keys,
       (SELECT count_if(has_weather_point) FROM mscids_dwl_test_gold.dim_municipality)     AS with_weather,
       (SELECT count_if(has_stop) FROM mscids_dwl_test_gold.dim_municipality)              AS with_stop,
       (SELECT count(*) FROM mscids_dwl_test_gold.dim_stop s
         LEFT JOIN mscids_dwl_test_gold.dim_municipality m ON m.municipality_sk = s.municipality_sk
         WHERE m.municipality_sk IS NULL)                                                   AS stops_without_municipality,
       (SELECT count(DISTINCT w.municipality_sk) FROM mscids_dwl_test_gold.dim_weather w
         LEFT JOIN mscids_dwl_test_gold.dim_municipality m ON m.municipality_sk = w.municipality_sk
         WHERE m.municipality_sk IS NULL)                                                   AS weather_points_without_municipality;
