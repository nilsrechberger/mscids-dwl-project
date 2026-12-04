-- Gold dimension dim_line: one row per operator x line id x line text x raw
-- product, as delivered in silver.istdaten, plus the unknown member -1.
-- Design: docs/gold_star_schema.md, section 4.5.
--
-- Written for the test environment (workgroup mscids-dwl-test, built from
-- mscids_dwl_test_silver). For prod, replace "test" with "prod" in the
-- database names and the bucket, and run in the workgroup mscids-dwl-prod.
-- Run each statement on its own.
--
-- Notes:
-- - Natural key: the full combination. In test (2026-11-20..24) there are
--   20,152 operator/line ids but 20,183 combinations, because a few line ids
--   change text or product (e.g. BUS vs Bus).
-- - line_id is very fine for trains (about one id per train number, 17,704
--   of 20,183 combinations in test). Use line_text or mode to group trains.
-- - line_sk is a hash of the natural key, so a full rebuild keeps all keys
--   stable and no MERGE is needed.
-- - mode standardises the raw product: Bus/BUS/Bua -> Bus, Zug -> Train,
--   Zahnradbahn -> Rack railway, Schiff -> Boat, empty -> Unknown.


-- 1) Table (Iceberg, like Silver).
CREATE TABLE IF NOT EXISTS mscids_dwl_test_gold.dim_line (
  line_sk                bigint,
  operator_id            string,
  operator_abbreviation  string,
  operator_name          string,
  line_id                string,
  line_text              string,
  product_raw            string,
  mode                   string
)
LOCATION 's3://mscids-dwl-data-test-807359647223/gold/dim_line/'
TBLPROPERTIES (
  'table_type'        = 'ICEBERG',
  'format'            = 'parquet',
  'write_compression' = 'zstd'
);


-- 2) Full rebuild: empty the table ...
DELETE FROM mscids_dwl_test_gold.dim_line;


-- 3) ... and fill it from Silver.
INSERT INTO mscids_dwl_test_gold.dim_line
SELECT from_big_endian_64(xxhash64(to_utf8(
           operator_id || '|' || line_id || '|' || line_text || '|' || product_raw))) AS line_sk,
       operator_id, operator_abbreviation, operator_name,
       line_id, line_text, product_raw,
       CASE upper(trim(product_raw))
            WHEN 'BUS'         THEN 'Bus'
            WHEN 'BUA'         THEN 'Bus'
            WHEN 'TRAM'        THEN 'Tram'
            WHEN 'ZUG'         THEN 'Train'
            WHEN 'METRO'       THEN 'Metro'
            WHEN 'ZAHNRADBAHN' THEN 'Rack railway'
            WHEN 'SCHIFF'      THEN 'Boat'
            ELSE 'Unknown' END                                    AS mode
FROM (
    SELECT coalesce(operator_id, '')  AS operator_id,
           coalesce(line_id, '')      AS line_id,
           coalesce(line_text, '')    AS line_text,
           coalesce(product_id, '')   AS product_raw,
           max(operator_abbreviation) AS operator_abbreviation,
           max(operator_name)         AS operator_name
    FROM mscids_dwl_test_silver.istdaten
    GROUP BY 1, 2, 3, 4
)
UNION ALL
SELECT -1, '', 'unknown', 'Unknown', '', '', '', 'Unknown';


-- 4) Check: one key per row in every mode (no hash collisions), all raw
--    spellings mapped. Test 2026-12-04: 20,184 rows (Train 17,704, Bus 2,124
--    with BUS and Bus, Rack railway 308, Tram 42, Boat 4, Metro 1, Unknown 1).
SELECT mode,
       count(*)                        AS lines,
       count(DISTINCT line_sk)         AS distinct_keys,
       array_agg(DISTINCT product_raw) AS raw_values
FROM mscids_dwl_test_gold.dim_line
GROUP BY mode
ORDER BY lines DESC;
