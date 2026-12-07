-- Gold dimension dim_stop: one row per stop number (first 7 digits of the
-- BPUIC, or derived from the SLOID, see notes) that occurs in silver.istdaten, plus the unknown member -1.
-- Design: docs/gold_star_schema.md, section 4.4.
--
-- Written for the test environment (workgroup mscids-dwl-test, built from
-- mscids_dwl_test_silver). For prod, replace "test" with "prod" in the
-- database names and the bucket, and run in the workgroup mscids-dwl-prod.
-- Run each statement on its own.
--
-- Notes:
-- - Driven by the stops in the Ist-Daten, so every stop event finds its stop;
--   attributes come from the latest atlas version (constant territory 2026,
--   decision D7). Stops without an atlas entry keep the Ist-Daten name.
-- - Stop number = first 7 digits of the BPUIC. Some operators deliver the
--   SLOID in the BPUIC field instead (TL, MBC, VMCV and a few Bernmobil stops,
--   2025-08 to mid 2025-10, about 10.7 M events): ch:1:sloid:92191 becomes
--   8592191 (85 + number with 5 digits), which matches the atlas number.
--   Before this fix all of them fell on the stop "ch:1:sl" (abroad).
-- - municipality_sk is the hash of the BFS number, computed exactly like in
--   dim_municipality. BFS numbers outside 1-6999 (Liechtenstein 7001-7011,
--   Buesingen 7101, Campione 7301) and missing numbers get -1 (abroad).
-- - Test 2026-11-20..24: 23,849 stops; 587 without atlas entry, 273 without
--   BFS number, 183 with a number >= 7000.


-- 1) Table (Iceberg, like Silver).
CREATE TABLE IF NOT EXISTS mscids_dwl_test_gold.dim_stop (
  stop_sk               bigint,
  stop_number           string,
  stop_name             string,
  municipality_sk       bigint,
  gdenr                 int,
  municipality_name     string,
  canton_abbreviation   string,
  locality_name         string,
  means_of_transport    string,
  wgs84_east            double,
  wgs84_north           double,
  is_abroad             boolean,
  in_service_points     boolean
)
LOCATION 's3://mscids-dwl-data-test-807359647223/gold/dim_stop/'
TBLPROPERTIES (
  'table_type'        = 'ICEBERG',
  'format'            = 'parquet',
  'write_compression' = 'zstd'
);


-- 2) Full rebuild: empty the table ...
DELETE FROM mscids_dwl_test_gold.dim_stop;


-- 3) ... and fill it from Silver.
INSERT INTO mscids_dwl_test_gold.dim_stop
SELECT from_big_endian_64(xxhash64(to_utf8(ev.stop_number)))          AS stop_sk,
       ev.stop_number,
       coalesce(sp.designation_official, ev.stop_name)                AS stop_name,
       IF(sp.municipality_gdenr BETWEEN 1 AND 6999,
          from_big_endian_64(xxhash64(to_utf8(CAST(sp.municipality_gdenr AS varchar)))),
          -1)                                                         AS municipality_sk,
       sp.municipality_gdenr                                          AS gdenr,
       sp.municipality_name,
       sp.canton_abbreviation,
       sp.locality_name,
       sp.means_of_transport,
       sp.wgs84_east,
       sp.wgs84_north,
       NOT coalesce(sp.municipality_gdenr BETWEEN 1 AND 6999, false)  AS is_abroad,
       sp.number IS NOT NULL                                          AS in_service_points
FROM (
    SELECT CASE WHEN stop_id_bpuic LIKE 'ch:%'
                THEN '85' || lpad(split_part(stop_id_bpuic, ':', 4), 5, '0')
                ELSE substr(stop_id_bpuic, 1, 7) END AS stop_number,
           max(stop_name)                          AS stop_name
    FROM mscids_dwl_test_silver.istdaten
    GROUP BY 1
) ev
LEFT JOIN mscids_dwl_test_silver.service_points sp
       ON sp.number = ev.stop_number
      AND sp.is_latest_version
UNION ALL
SELECT -1, '', 'unknown', -1, NULL, NULL, NULL, NULL, NULL, NULL, NULL, true, false;


-- 4) Check. Test 2026-12-04: 23,850 stops and keys, 1,044 abroad (incl. -1),
--    588 without atlas entry, 2,048 Swiss municipalities, 0 Swiss stops
--    without coordinates.
SELECT count(*)                          AS stops,
       count(DISTINCT stop_sk)           AS distinct_keys,
       count_if(is_abroad)               AS abroad,
       count_if(NOT in_service_points)   AS without_service_point,
       count(DISTINCT gdenr) FILTER (WHERE NOT is_abroad) AS municipalities,
       count_if(NOT is_abroad AND wgs84_east IS NULL)     AS swiss_without_coordinates
FROM mscids_dwl_test_gold.dim_stop;
