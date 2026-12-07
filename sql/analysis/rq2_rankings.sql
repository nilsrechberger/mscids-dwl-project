-- RQ2: In which municipalities is public transport least punctual, and does
-- this stay the same over time?
--   KR1: punctuality rate and average delay for every municipality with
--        >= 500 observed stops (here: usable arrivals).
--   KR2: top and bottom 20 municipalities; the ranking counts as stable if
--        Spearman's rho >= 0.7 between the first and second half of the period.
-- Results and interpretation: docs/analysis_results.md, section RQ2.
--
-- Runs on the prod Gold layer (workgroup mscids-dwl-prod). All queries read
-- the aggregate fact fact_punctuality_hourly (about 32 M rows) and exclude
-- stops abroad (municipality_sk = -1). Period 2025-08-01 to 2026-12-06,
-- halves split at 2026-04-04 (246 / 247 days). Run each statement on its own;
-- results were saved as CSV (file names in the comments).
--
-- Punctuality rate = punctual_arrivals / usable_arrivals (arrival < 180 s late,
-- early arrivals count as punctual). Average delay is reported raw and with
-- early arrivals set to 0 (decision D3).


-- 1) KR1: all municipalities with >= 500 usable arrivals -> rq2_municipalities.csv
WITH m AS (
    SELECT d.gdenr,
           d.municipality_name,
           d.district_name,
           d.canton_abbreviation,
           sum(f.stop_events)                AS stop_events,
           sum(f.usable_arrivals)            AS usable_arrivals,
           sum(f.punctual_arrivals)          AS punctual_arrivals,
           sum(f.sum_arrival_delay_seconds)  AS sum_delay,
           sum(f.sum_positive_delay_seconds) AS sum_positive_delay,
           sum(f.cancelled_events)           AS cancelled_events
    FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
    JOIN mscids_dwl_prod_gold.dim_municipality d
      ON d.municipality_sk = f.municipality_sk
    WHERE f.municipality_sk <> -1
    GROUP BY 1, 2, 3, 4
)
SELECT rank() OVER (ORDER BY CAST(punctual_arrivals AS double) / usable_arrivals ASC) AS rank_least_punctual,
       gdenr,
       municipality_name,
       district_name,
       canton_abbreviation,
       stop_events,
       usable_arrivals,
       round(100.0 * punctual_arrivals / usable_arrivals, 2)          AS punctuality_pct,
       round(CAST(sum_delay AS double) / usable_arrivals, 1)          AS avg_delay_s,
       round(CAST(sum_positive_delay AS double) / usable_arrivals, 1) AS avg_delay_pos_s,
       round(100.0 * cancelled_events / stop_events, 2)               AS cancellation_pct,
       round(100.0 * usable_arrivals / stop_events, 1)                AS usable_pct
FROM m
WHERE usable_arrivals >= 500
ORDER BY rank_least_punctual;


-- 2) KR2: bottom and top 20 municipalities -> rq2_top_bottom20.csv
WITH m AS (
    SELECT d.gdenr,
           d.municipality_name,
           d.district_name,
           d.canton_abbreviation,
           sum(f.usable_arrivals)           AS usable_arrivals,
           sum(f.punctual_arrivals)         AS punctual_arrivals,
           sum(f.sum_arrival_delay_seconds) AS sum_delay
    FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
    JOIN mscids_dwl_prod_gold.dim_municipality d
      ON d.municipality_sk = f.municipality_sk
    WHERE f.municipality_sk <> -1
    GROUP BY 1, 2, 3, 4
),
r AS (
    SELECT m.*,
           rank() OVER (ORDER BY CAST(punctual_arrivals AS double) / usable_arrivals ASC) AS rank_least_punctual,
           count(*) OVER ()                                                               AS n_municipalities
    FROM m
    WHERE usable_arrivals >= 500
)
SELECT CASE WHEN rank_least_punctual <= 20 THEN 'bottom 20 (least punctual)'
            ELSE 'top 20 (most punctual)' END                 AS grp,
       rank_least_punctual,
       municipality_name,
       district_name,
       canton_abbreviation,
       usable_arrivals,
       round(100.0 * punctual_arrivals / usable_arrivals, 2) AS punctuality_pct,
       round(CAST(sum_delay AS double) / usable_arrivals, 1) AS avg_delay_s
FROM r
WHERE rank_least_punctual <= 20
   OR rank_least_punctual > n_municipalities - 20
ORDER BY rank_least_punctual;


-- 3) KR2: stability of the municipality ranking -> rq2_ranking_stability.csv
--    Spearman's rho = Pearson correlation of the ranks. Only municipalities
--    with >= 500 usable arrivals in both halves.
WITH h AS (
    SELECT f.municipality_sk,
           CASE WHEN f.operating_date < DATE '2026-04-04' THEN 1 ELSE 2 END AS half,
           sum(f.usable_arrivals)           AS usable_arrivals,
           sum(f.punctual_arrivals)         AS punctual_arrivals,
           sum(f.sum_arrival_delay_seconds) AS sum_delay
    FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
    WHERE f.municipality_sk <> -1
    GROUP BY 1, 2
),
p AS (
    SELECT municipality_sk,
           max(IF(half = 1, usable_arrivals)) AS usable_1,
           max(IF(half = 2, usable_arrivals)) AS usable_2,
           max(IF(half = 1, CAST(punctual_arrivals AS double) / nullif(usable_arrivals, 0))) AS punct_1,
           max(IF(half = 2, CAST(punctual_arrivals AS double) / nullif(usable_arrivals, 0))) AS punct_2,
           max(IF(half = 1, CAST(sum_delay AS double) / nullif(usable_arrivals, 0)))         AS delay_1,
           max(IF(half = 2, CAST(sum_delay AS double) / nullif(usable_arrivals, 0)))         AS delay_2
    FROM h
    GROUP BY 1
),
r AS (
    SELECT rank() OVER (ORDER BY punct_1) AS r_punct_1,
           rank() OVER (ORDER BY punct_2) AS r_punct_2,
           rank() OVER (ORDER BY delay_1) AS r_delay_1,
           rank() OVER (ORDER BY delay_2) AS r_delay_2
    FROM p
    WHERE usable_1 >= 500 AND usable_2 >= 500
)
SELECT count(*)                             AS municipalities_compared,
       round(corr(r_punct_1, r_punct_2), 3) AS spearman_rho_punctuality,
       round(corr(r_delay_1, r_delay_2), 3) AS spearman_rho_avg_delay
FROM r;


-- 4) Plausibility check of outliers by operator, mode and month (not saved;
--    findings in docs/analysis_results.md). Eisten = 6282, Ligerz = 740.
SELECT d.municipality_name,
       om.operator_name,
       om.mode,
       date_trunc('month', f.operating_date)                                            AS month,
       sum(f.usable_arrivals)                                                           AS usable_arrivals,
       round(100.0 * sum(f.punctual_arrivals) / nullif(sum(f.usable_arrivals), 0), 2)   AS punctuality_pct,
       round(CAST(sum(f.sum_arrival_delay_seconds) AS double) / nullif(sum(f.usable_arrivals), 0), 1)  AS avg_delay_s,
       round(CAST(sum(f.sum_positive_delay_seconds) AS double) / nullif(sum(f.usable_arrivals), 0), 1) AS avg_delay_pos_s
FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
JOIN mscids_dwl_prod_gold.dim_municipality d   ON d.municipality_sk = f.municipality_sk
JOIN mscids_dwl_prod_gold.dim_operator_mode om ON om.operator_mode_sk = f.operator_mode_sk
WHERE d.gdenr IN (6282, 740)
GROUP BY 1, 2, 3, 4
ORDER BY 1, 2, 3, 4;


-- 5) District ranking with punctuality per half -> rq2_districts.csv
--    Spearman's rho of the districts is computed from the two half columns
--    (average ranks for ties).
WITH b AS (
    SELECT d.district_number,
           d.district_name,
           d.canton_abbreviation,
           count(DISTINCT d.gdenr)                                                AS municipalities,
           sum(f.stop_events)                                                     AS stop_events,
           sum(f.usable_arrivals)                                                 AS usable_arrivals,
           sum(f.punctual_arrivals)                                               AS punctual_arrivals,
           sum(f.sum_arrival_delay_seconds)                                       AS sum_delay,
           sum(f.sum_positive_delay_seconds)                                      AS sum_positive_delay,
           sum(f.cancelled_events)                                                AS cancelled_events,
           sum(IF(f.operating_date <  DATE '2026-04-04', f.usable_arrivals,   0)) AS usable_1,
           sum(IF(f.operating_date <  DATE '2026-04-04', f.punctual_arrivals, 0)) AS punctual_1,
           sum(IF(f.operating_date >= DATE '2026-04-04', f.usable_arrivals,   0)) AS usable_2,
           sum(IF(f.operating_date >= DATE '2026-04-04', f.punctual_arrivals, 0)) AS punctual_2
    FROM mscids_dwl_prod_gold.fact_punctuality_hourly f
    JOIN mscids_dwl_prod_gold.dim_municipality d
      ON d.municipality_sk = f.municipality_sk
    WHERE f.municipality_sk <> -1
    GROUP BY 1, 2, 3
)
SELECT rank() OVER (ORDER BY CAST(punctual_arrivals AS double) / usable_arrivals ASC) AS rank_least_punctual,
       district_number,
       district_name,
       canton_abbreviation,
       municipalities,
       stop_events,
       usable_arrivals,
       round(100.0 * punctual_arrivals / usable_arrivals, 2)          AS punctuality_pct,
       round(CAST(sum_delay AS double) / usable_arrivals, 1)          AS avg_delay_s,
       round(CAST(sum_positive_delay AS double) / usable_arrivals, 1) AS avg_delay_pos_s,
       round(100.0 * cancelled_events / stop_events, 2)               AS cancellation_pct,
       round(100.0 * usable_arrivals / stop_events, 1)                AS usable_pct,
       round(100.0 * punctual_1 / nullif(usable_1, 0), 2)             AS punctuality_pct_half1,
       round(100.0 * punctual_2 / nullif(usable_2, 0), 2)             AS punctuality_pct_half2
FROM b
WHERE usable_arrivals >= 500
ORDER BY rank_least_punctual;
