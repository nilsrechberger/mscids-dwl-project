-- RQ4: How far can RQ1-RQ3 be trusted? (data quality)
--   KR1: >= 95 % of stops can be assigned to a municipality.
--   KR2 (decision D4): >= 85 % of arrivals have a usable, measured delay,
--        reported per mode, operator and municipality; no duplicate stop
--        events (same operating day, trip and stop).
--   KR3: >= 95 % of scheduled pipeline runs succeed (Step Functions history,
--        not in Athena).
-- Results and interpretation: docs/analysis_results.md, section RQ4.
--
-- Runs on prod (workgroup mscids-dwl-prod). Queries 1-4 read the event-level
-- fact fact_stop_event (1.17 billion rows, few columns), queries 5-7 Silver.
-- Run each statement on its own; results of 1-3 were saved as CSV.
-- Expected arrivals = scheduled arrival present, not cancelled, not a
-- pass-through (first stops and cancelled stops have no measured arrival).


-- 1) KR1: assignment of stops to municipalities -> rq4_stop_assignment.csv
WITH s AS (
    SELECT f.stop_sk,
           count(*)                       AS stop_events,
           count_if(f.is_usable_arrival)  AS usable_arrivals
    FROM mscids_dwl_prod_gold.fact_stop_event f
    GROUP BY 1
)
SELECT CASE WHEN ds.stop_sk IS NULL              THEN 'not in dim_stop'
            WHEN ds.stop_number LIKE '85%'       THEN 'Swiss network (85)'
            ELSE 'foreign network' END                      AS network,
       CASE WHEN ds.stop_sk IS NULL              THEN 'unknown stop'
            WHEN ds.municipality_sk <> -1        THEN 'Swiss municipality'
            WHEN ds.gdenr BETWEEN 7000 AND 7999  THEN 'Liechtenstein / enclave'
            ELSE 'abroad / no municipality' END             AS assignment,
       count(*)                                             AS stops,
       sum(s.stop_events)                                   AS stop_events,
       sum(s.usable_arrivals)                               AS usable_arrivals
FROM s
LEFT JOIN mscids_dwl_prod_gold.dim_stop ds ON ds.stop_sk = s.stop_sk
GROUP BY 1, 2
ORDER BY 1, 2;


-- 2) KR2: usable share overall, per mode and per operator -> rq4_usable_mode_operator.csv
WITH e AS (
    SELECT l.mode,
           l.operator_name,
           count(*)                                                         AS stop_events,
           count_if(f.scheduled_arrival IS NOT NULL
                    AND NOT f.is_cancelled AND NOT f.is_pass_through)       AS expected_arrivals,
           count_if(f.is_usable_arrival
                    AND NOT f.is_cancelled AND NOT f.is_pass_through)       AS usable_arrivals
    FROM mscids_dwl_prod_gold.fact_stop_event f
    JOIN mscids_dwl_prod_gold.dim_line l ON l.line_sk = f.line_sk
    WHERE f.municipality_sk <> -1
    GROUP BY 1, 2
)
SELECT CASE WHEN grouping(mode, operator_name) = 3 THEN 'total'
            WHEN grouping(operator_name) = 1       THEN 'mode'
            ELSE 'operator' END                                           AS level,
       mode,
       operator_name,
       sum(stop_events)                                                   AS stop_events,
       sum(expected_arrivals)                                             AS expected_arrivals,
       sum(usable_arrivals)                                               AS usable_arrivals,
       round(100.0 * sum(usable_arrivals) / nullif(sum(expected_arrivals), 0), 2) AS usable_pct,
       sum(usable_arrivals) >= 0.85 * sum(expected_arrivals)              AS meets_85
FROM e
GROUP BY GROUPING SETS ((), (mode), (mode, operator_name))
ORDER BY level DESC, mode, expected_arrivals DESC;


-- 3) KR2: usable share per municipality -> rq4_usable_municipality.csv
SELECT d.gdenr,
       d.municipality_name,
       d.district_name,
       d.canton_abbreviation,
       count(*)                                                         AS stop_events,
       count_if(f.scheduled_arrival IS NOT NULL
                AND NOT f.is_cancelled AND NOT f.is_pass_through)       AS expected_arrivals,
       count_if(f.is_usable_arrival
                AND NOT f.is_cancelled AND NOT f.is_pass_through)       AS usable_arrivals,
       round(100.0 * count_if(f.is_usable_arrival AND NOT f.is_cancelled AND NOT f.is_pass_through)
             / nullif(count_if(f.scheduled_arrival IS NOT NULL AND NOT f.is_cancelled AND NOT f.is_pass_through), 0), 2) AS usable_pct
FROM mscids_dwl_prod_gold.fact_stop_event f
JOIN mscids_dwl_prod_gold.dim_municipality d ON d.municipality_sk = f.municipality_sk
WHERE f.municipality_sk <> -1
GROUP BY 1, 2, 3, 4
ORDER BY usable_pct;


-- 4) KR2: duplicates. Same key = day, trip, stop; exact = also same scheduled
--    times. 2026-12-07 (before the fix): 1,169,739,489 events, 9,835,459 keys
--    repeated, 19,385,453 extra rows, 1,957,431 exact duplicate rows.
--    2026-12-08 (after the rebuild with dedup): 1,171,516,379 events, 8,538,530
--    keys repeated, 8,565,723 extra rows, 129,522 rows with the same times
--    (copies with a different measured delay, kept on purpose).
WITH k AS (
    SELECT operating_date,
           trip_id,
           stop_sk,
           count(*)                                                          AS n,
           count(DISTINCT coalesce(CAST(scheduled_arrival   AS varchar), '') || '|' ||
                          coalesce(CAST(scheduled_departure AS varchar), '')) AS n_distinct_times
    FROM mscids_dwl_prod_gold.fact_stop_event
    GROUP BY 1, 2, 3
)
SELECT sum(n)                                   AS stop_events,
       count_if(n > 1)                          AS keys_repeated,
       sum(IF(n > 1, n - 1, 0))                 AS extra_rows_same_key,
       sum(n - n_distinct_times)                AS exact_duplicate_rows
FROM k;


-- 5) Duplicates: do the copies differ in the measured delay? (top 10 operators)
WITH k AS (
    SELECT operating_date, trip_id, stop_sk, line_sk, scheduled_arrival, scheduled_departure,
           count(*)                                                        AS n,
           count(DISTINCT coalesce(arrival_delay_seconds, -999999))       AS distinct_arrival_delays,
           count(DISTINCT coalesce(departure_delay_seconds, -999999))     AS distinct_departure_delays,
           count(DISTINCT is_cancelled)                                    AS distinct_cancel_flags
    FROM mscids_dwl_prod_gold.fact_stop_event
    GROUP BY 1, 2, 3, 4, 5, 6
    HAVING count(*) > 1
)
SELECT l.operator_name,
       count(*)                                                    AS duplicate_keys,
       count_if(distinct_arrival_delays = 1
                AND distinct_departure_delays = 1
                AND distinct_cancel_flags = 1)                     AS identical_copies,
       count_if(distinct_arrival_delays > 1)                       AS different_arrival_delay,
       count_if(distinct_cancel_flags > 1)                         AS different_cancel_flag
FROM k
JOIN mscids_dwl_prod_gold.dim_line l ON l.line_sk = k.line_sk
GROUP BY 1
ORDER BY duplicate_keys DESC
LIMIT 10;


-- 6) Duplicates: is the circulation ID (vehicle) filled? (Silver)
WITH k AS (
    SELECT operating_date, trip_id, substr(stop_id_bpuic, 1, 7) AS stop_number,
           scheduled_arrival, scheduled_departure,
           max(operator_name)                                       AS operator_name,
           count(*)                                                 AS n,
           count_if(circulation_id IS NULL OR circulation_id = '')  AS rows_without_circulation
    FROM mscids_dwl_prod_silver.istdaten
    WHERE operating_date BETWEEN DATE '2025-08-01' AND DATE '2026-12-06'
    GROUP BY 1, 2, 3, 4, 5
    HAVING count(*) > 1
)
SELECT operator_name,
       count(*)                               AS duplicate_keys,
       count_if(rows_without_circulation = 0) AS circulation_filled,
       count_if(rows_without_circulation = n) AS circulation_empty
FROM k
GROUP BY 1
ORDER BY duplicate_keys DESC
LIMIT 10;


-- 7) SLOID instead of BPUIC in silver.istdaten.stop_id_bpuic, per month and
--    operator, and whether "85" + number matches an atlas stop.
--    2026-12-07: TL, MBC, VMCV (and a few Bernmobil stops), 2025-08 to
--    2025-10, about 10.7 M events, 99.99 % match.
SELECT date_trunc('month', operating_date)                                        AS month,
       operator_name,
       count(*)                                                                   AS stop_events,
       count_if(stop_id_bpuic LIKE 'ch:%')                                        AS bpuic_contains_sloid,
       round(100.0 * count_if(stop_id_bpuic LIKE 'ch:%') / count(*), 1)           AS pct_sloid,
       count_if(stop_id_bpuic LIKE 'ch:%'
                AND contains(m.numbers, '85' || lpad(split_part(stop_id_bpuic, ':', 4), 5, '0'))) AS sloid_maps_to_stop
FROM mscids_dwl_prod_silver.istdaten
CROSS JOIN (SELECT array_agg(DISTINCT number) AS numbers FROM mscids_dwl_prod_silver.service_points) m
WHERE operating_date BETWEEN DATE '2025-08-01' AND DATE '2026-12-06'
GROUP BY 1, 2
HAVING count_if(stop_id_bpuic LIKE 'ch:%') > 0
ORDER BY 1, bpuic_contains_sloid DESC;


-- KR3 is not measured in Athena. Count the Step Functions executions per
-- state machine and status in CloudShell (prod; executions are kept 90 days):
--
-- for sm in $(aws stepfunctions list-state-machines \
--              --query "stateMachines[?contains(name, '-prod-')].stateMachineArn" --output text); do
--   name=${sm##*:}
--   echo "=== $name"
--   aws stepfunctions list-executions --state-machine-arn "$sm" \
--       --query "executions[].[status, startDate]" --output text \
--     | awk '{count[$1]++; if (min=="" || $2<min) min=$2; if ($2>max) max=$2}
--            END {for (s in count) printf "  %-10s %5d\n", s, count[s];
--                 printf "  from %s\n  to   %s\n", substr(min,1,10), substr(max,1,10)}'
-- done
