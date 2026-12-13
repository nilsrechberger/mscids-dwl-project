# Analysis results (RQ1–RQ4)

Results of the research questions on the prod Gold layer (`mscids_dwl_prod_gold`, see [gold_star_schema.md](gold_star_schema.md)). The queries are in [`sql/analysis/`](../sql/analysis); the result tables were saved as CSV outside the repository (project folder `analysis/`).

> **Note (2026-12-08):** RQ2–RQ4 were run again after the full Gold rebuild of 2026-12-08 (stop key fix for the SLOID in the BPUIC field and dedup, see RQ4). The conclusions did not change; most figures moved by less than 0.1.
>
> **Note (2026-12-13):** RQ1 was run on prod after the weather backfill (August to November 2026) and the second Gold pass (`dim_weather`, both facts for 2026-08-01..2026-12-07 and 2026-07-31). The period and the figures of RQ2–RQ4 did not change.

**Data basis for all results:** operating days 2025-08-01 to 2026-12-07 (494 days), 1,171,516,379 stop events in `fact_stop_event` after the rebuild. Stops abroad (`municipality_sk = -1`) are excluded from every KPI. Punctual = arrival less than 180 s late among the arrivals with a usable, measured delay; early arrivals count as punctual. Average delay is given raw and with early arrivals set to 0 (D3).

## RQ1 – Weather and punctuality

**Question:** Does bad weather make public transport less punctual, and by how much?
**Queries:** [`sql/analysis/rq1_weather.sql`](../sql/analysis/rq1_weather.sql) (queries 1–5, run 2026-12-13 on prod) and [`scripts/rq1_regression.py`](../scripts/rq1_regression.py) on the export of query 5.

**Coverage:** 99.97–99.99 % of the usable Swiss arrivals have weather in every month (`rq1_weather_coverage.csv`). The rest are Cama and Busswil bei Melchnau (no weather point), the repeated hour of the October clock change and, most likely, the first local hour of 2025-08-01 (August 2025 has 743 instead of 744 weather hours).

### Descriptive: punctuality per weather class

Pooled over 1.0 billion usable arrivals (`rq1_weather_classes.csv`; same figures as BI2 in Tableau):

| Variable | Class | Share of arrivals | Punctuality | Avg. delay |
|---|---|---|---|---|
| Precipitation | dry (< 0.1 mm/h) | 79.4 % | 86.8 % | 85.5 s |
| | light (0.1–1 mm/h) | 16.0 % | 86.1 % | 89.2 s |
| | rain (≥ 1 mm/h) | 4.7 % | 84.8 % | 95.0 s |
| Wind (mean, 10 m) | calm (< 10 km/h) | 80.2 % | 86.7 % | 86.4 s |
| | moderate (10–20 km/h) | 17.3 % | 86.6 % | 86.8 s |
| | windy (≥ 20 km/h) | 2.6 % | 85.5 % | 89.8 s |
| Snowfall | yes | 1.6 % | 85.9 % | 91.5 s |
| Frost (< 0 °C) | yes | 5.8 % | 89.9 % | 73.9 s |

These figures are not controlled for place, hour or mode (rain is more frequent in the mountains and the south, frost at night and in winter).

### KR1 – Rainy vs. dry hours within the same municipality

Per municipality (and per mode) the average delay in rainy hours minus that in dry hours, then the mean over the municipalities with a 95 % CI; at least 100 usable arrivals in rainy and in dry hours (`rq1_rain_vs_dry.csv`). Differences between places cancel out.

| Mode | Municipalities | Difference (95 % CI) | Punctuality | Municipalities with rain worse |
|---|---|---|---|---|
| All modes | 2,043 | **+9.5 s (9.0 to 10.0)** | −2.03 pp | 88.4 % |
| Bus | 1,923 | +7.8 s (7.3 to 8.4) | −1.75 pp | 84.6 % |
| Train | 862 | +20.5 s (19.8 to 21.3) | −3.80 pp | 96.3 % |
| Tram | 56 | +8.9 s (7.7 to 10.2) | −1.83 pp | 94.6 % |

Metro, rack railway and boat have too few municipalities for a statement. By hour (`rq1_rain_by_hour.csv`), the rain effect is largest in the morning rush (07:00 +23.5 s, 08:00 +29.8 s) and in the evening rush (17:00 +14.5 s, 18:00 +17.7 s), and close to zero at midday.

**Status:** reached. Rainy hours are clearly and significantly worse, for trains more than twice as much as for buses.

### KR2 – Regression

Weighted least squares of the average delay of a cell (operating date × hour × municipality × mode), weights = usable arrivals, standard errors clustered by municipality. Fixed 5 % sample of date × hour × municipality: 1,260,997 cells, 49.5 M usable arrivals, 2,051 municipalities, 494 days (`rq1_regression.csv`, `rq1_regression_summary.txt`). Controls: hour, weekday and mode (M2 adds snowfall and canton).

| Model | Term | Effect | 95 % CI | p |
|---|---|---|---|---|
| M1 | precipitation, per mm/h | +4.6 s | 3.5 to 5.7 | < 0.001 |
| M1 | wind speed, per 10 km/h | −3.8 s | −7.5 to −0.1 | 0.04 |
| M1 | frost | −6.2 s | −8.2 to −4.1 | < 0.001 |
| M2 | precipitation, per mm/h | +3.9 s | 2.9 to 4.9 | < 0.001 |
| M2 | snowfall, per cm/h | +12.9 s | −5.0 to 30.8 | 0.16 |
| M3 | light rain vs. dry | +3.0 s | 1.0 to 5.0 | 0.004 |
| M3 | **rain vs. dry** | **+9.8 s** | 8.1 to 11.6 | < 0.001 |
| M3 | moderate wind vs. calm | −4.4 s | −7.7 to −1.2 | 0.007 |
| M3 | windy vs. calm | −3.0 s | −11.4 to 5.3 | 0.48 |

R² is 0.125 (M1, M3) and 0.154 (M2): the models explain a small part of the variation of delays; weather is one factor among many.

**Interpretation.** Rain increases the average delay by about 10 s per arrival after controlling for hour, weekday and mode, the same size as the within-municipality comparison of KR1. Wind has no practically relevant effect (small and partly negative; strong wind not significant). Snowfall points in the expected direction but is not significant, because snow hours are rare. Frost hours are about 6 s *less* delayed even within the same hour, so the time of day does not explain this; a seasonal effect (frost days fall in winter, the model has no month control) is a possible but untested explanation.

**Comparison:** the weekday rush hour adds 23.0 s (RQ3), rain about 10 s. Weather matters, but less than the time of day.

**Status:** reached.

## RQ2 – Least punctual municipalities and stability over time

**Question:** In which municipalities is public transport least punctual, and does this stay the same over time?
**Queries:** [`sql/analysis/rq2_rankings.sql`](../sql/analysis/rq2_rankings.sql) (run 2026-12-08, after the rebuild).

### KR1 – Punctuality per municipality

- 2,049 of the 2,055 municipalities with a stop reach the threshold of 500 usable arrivals (smallest: 844). Over 16 months the threshold removes almost nothing.
- Punctuality ranges from 43.1 % (Eisten VS) to 99.6 % (Olsberg AG), median 88.1 %; median average delay 82.6 s.
- Result table: `rq2_municipalities.csv` (rank, punctuality, both average delays, cancellation rate, share of usable arrivals).

**Status:** reached.

### KR2 – Top and bottom 20, stability

- The bottom 20 are mostly mountain and rural areas: 7 in Valais (5 of them in the district of Visp: Saas valley, Stalden, Visperterminen), 4 in Fribourg, 3 in Bern, 2 in Graubünden. The top 20 lie in the Mittelland and the agglomerations: 7 in Bern, 4 each in Zurich and Basel-Landschaft, 3 in Aargau. Table: `rq2_top_bottom20.csv`.
- Halves: 2025-08-01 to 2026-04-04 and 2026-04-05 to 2026-12-07 (247 days each). 2,032 municipalities have at least 500 usable arrivals in both halves.
- Spearman's ρ between the halves: **0.906** for punctuality and **0.917** for the average delay (`rq2_ranking_stability.csv`).

**Status:** reached (ρ ≥ 0.7). Where punctuality is poor, it stays poor.

### District level

144 districts (cantons without districts appear as one unit, e.g. `Kt. Nidwalden`). Table: `rq2_districts.csv`.

- Punctuality ranges from 75.1 % (Lugano TI) to 95.5 % (Kt. Obwalden), median 86.9 %.
- Least punctual: Lugano, Visp, Hérens, Viamala, Kt. Nidwalden, La Glâne, Moesa, Luzern-Stadt, La Gruyère, Kt. Neuchâtel. Two types of hotspot appear: mountain valleys with long bus lines (Visp, Hérens, Viamala, Moesa) and urban centres with heavy road traffic (Lugano, Luzern-Stadt).
- Most punctual: Kt. Obwalden, Waldenburg, Andelfingen, Sissach, Thal, Emmental, Meilen, Entremont, Dorneck, Horgen.
- Spearman's ρ between the halves (average ranks): **0.884**, so the district ranking is stable too.

### Plausibility checks

- **Eisten (rank 1):** a single operator and mode (PostAuto, bus), 96.9 % of arrivals usable. The raw and the clipped average delay are almost equal (240.0 / 240.4 s), so buses are late, not early. The delay is present in all 17 months (204–294 s) and is highest in summer (August 2025 294 s, June–October 2026 245–272 s). Along the Saas valley line the delay is highest in the lower and middle valley (Staldenried 232 s, Stalden 181 s, Saas-Balen 183 s) and lower at the top (Saas-Grund 91 s, Saas-Fee 59 s). A structural hotspot, not a data error.
- **Ligerz (rank 2,035, 98.7 % punctual):** PostAuto buses arrive about 2–3 minutes early on average (raw −167 s), while late arrivals are only slightly late (clipped 16 s). This shows why both averages are reported: the punctuality rate does not penalise early arrivals.

### Limitations (for RQ4)

- Some municipalities and districts rank on a thin share of usable arrivals: Zielebach (rank 4) 39 %, district of Emmental 20.9 % (operator Busland AG with 2 % usable, section 7 of the Gold design).
- Ligerz: usable arrivals drop from about 1,100 to 133 per month in September–October 2026; Verkehrsbetriebe Biel have no usable arrivals there from April 2026. No train events are assigned to Ligerz (open: check the stop assignment in `dim_stop`).

## RQ3 – Time patterns of delays and cancellations

**Question:** When do delays and cancellations peak: by hour, weekday and transport mode?
**Queries:** [`sql/analysis/rq3_time_patterns.sql`](../sql/analysis/rq3_time_patterns.sql) (run 2026-12-08, after the rebuild). The hour is the scheduled arrival hour (else departure); rush hours are the hours starting at 6, 7, 8, 16, 17 and 18.

### KR1 – Hour × weekday and mode

- All 168 hour × weekday combinations are filled (`rq3_hour_weekday.csv`).
- **The evening peak dominates.** Punctuality by hour (all days) drops from 86–89 % during the day to 84.1 % at 15:00, 79.2 % at 16:00, **74.6 % at 17:00** and 82.8 % at 18:00. The morning peak is much milder (06:00 93.5 %, 07:00 88.4 %, 08:00 86.8 %). The four least punctual cells are Monday to Thursday at 17:00 (68.9–72.8 %, average delay 142–162 s).
- Most punctual are the early mornings and weekend mornings (05:00–07:00, 95–96 %).
- By weekday: Tuesday to Friday 85.0–85.4 %, Monday 87.3 %, Saturday 88.5 %, Sunday 91.4 %.
- Night hours 01:00–02:00 are less punctual (83–85 %) and have the highest cancellation rates (Monday and Tuesday 02:00–03:00, 4.0–5.4 %), on small volumes (night services, probably construction work).
- By mode (`rq3_mode.csv`):

| Mode | Stop events | Punctuality | Avg. delay (raw / ≥ 0) | Cancellation rate | Usable |
|---|---|---|---|---|---|
| Train | 79.1 M | 93.8 % | 50 / 60 s | 2.40 % | 85.7 % |
| Tram | 116.6 M | 90.6 % | 69 / 76 s | 1.54 % | 90.8 % |
| Bus | 947.3 M | 85.5 % | 92 / 99 s | 0.49 % | 87.0 % |
| Other: Metro | 2.1 M | 93.5 % | 74 / 77 s | 0.12 % | 86.2 % |
| Other: Rack railway | 0.8 M | 95.0 % | −14 / 37 s | 0.45 % | 45.2 % |
| Other: Boat | 0.4 M | 62.7 % | 175 / 184 s | 6.37 % | 32.3 % |
| Other: Unknown | 0.01 M | 82.6 % | 207 / 215 s | 48.87 % | 38.7 % |

Buses carry 83 % of all stop events and are the least punctual of the main modes; trains are the most punctual but have the highest cancellation rate of the main modes. Boats look poor, but only a third of their arrivals have a usable delay (RQ4).

**Status:** reached.

### KR2 – Rush hours vs. other hours

Unit of analysis is the operating day: per day the average delay in rush hours minus the other hours, then the mean over the days with a 95 % confidence interval (`rq3_rush_hour.csv`). An event-level CI would be far too narrow, because delays of one day are not independent.

| Days | n | Rush hours | Other hours | Difference (95 % CI) | Punctuality difference | Days with rush worse |
|---|---|---|---|---|---|---|
| Mon–Fri | 352 | 104.2 s | 81.2 s | **+23.0 s (21.2 to 24.8)** | −5.4 pp | 89.2 % |
| Sat–Sun | 142 | 71.8 s | 73.7 s | −2.0 s (−3.3 to −0.7) | +0.5 pp | 40.1 % |
| All days | 494 | 94.9 s | 79.0 s | +15.8 s (14.2 to 17.5) | −3.7 pp | 75.1 % |

On working days the rush hours are clearly and significantly worse (23 s more average delay and 5.4 percentage points less punctuality, on almost nine of ten days). On weekends the effect disappears (the 2 s in favour of the rush hours are statistically different from 0, but negligible). Practically, the effect comes mainly from the evening peak (16:00–18:00), not from the morning. Cancellation rate per mode: see the table above.

**Status:** reached.

## RQ4 – Data quality

**Question:** How far can RQ1–RQ3 be trusted?
**Queries:** [`sql/analysis/rq4_data_quality.sql`](../sql/analysis/rq4_data_quality.sql) (queries 1–4 run 2026-12-08 after the full rebuild; queries 5–7 read Silver and were run on 2026-12-07).

### KR1 – Stops assigned to a municipality

Of the stops in the Swiss network (BPUIC prefix 85) that occur in the facts, 24,281 of 24,521 (**99.0 %**) are assigned to a Swiss municipality, with 99.4 % of their stop events. The rest are 178 stops in Liechtenstein and the enclaves (out of scope by design) and 62 stops without municipality; without Liechtenstein and the enclaves the share is 99.75 %. Stops of foreign networks: 1,244, with 1.5 % of all stop events. `rq4_stop_assignment.csv`.

**Status:** reached.

### KR2 – Usable measured delays

Expected arrivals = stop events with a scheduled arrival, not cancelled and not a pass-through (first stops and cancelled stops cannot have a measured arrival). Swiss municipalities only.

- **Overall: 93.4 %** of expected arrivals have a usable, measured delay (≥ 85 %: reached).
- By mode: Tram 96.6 %, Train 96.2 %, Bus 92.8 %, Metro 92.7 %; below 85 %: Boat 62.2 %, Rack railway 58.3 % (`rq4_usable_mode_operator.csv`).
- By operator: 72 of 203 operators are below 85 %, but they carry only 5.9 % of the expected arrivals. The largest are VB St. Gallen 54 %, BOGG Olten 67 %, Busbetrieb Aarau 63 %, Busland 3.1 %, Aargau Verkehr 68 %, Regiobus Gossau 43 % and Regionalbus Lenzburg 66 %; three boat operators (Lake Lucerne, two BLS units) have no measured arrival at all.
- By municipality: median 97.0 %, but 214 of 2,055 municipalities are below 85 % and 46 below 50 % (7.3 % of the expected arrivals). They cluster where the weak bus operators run: Emmental (30 municipalities), Lenzburg, Olten, Gösgen, Zofingen, Morges (`rq4_usable_municipality.csv`). Rankings of these municipalities (RQ2) rest on a part of the traffic only.

**Duplicates.** Before the fix, a key of operating day, trip and stop occurred more than once for 9.8 M keys (19.4 M extra rows, 1.66 %), with the same scheduled times as well for 1.96 M extra rows (0.17 %); Gold equalled Silver row for row, so nothing came from the Gold build. Two causes:

1. **SLOID in the BPUIC field** (most "duplicates" of TL, MBC, VMCV): from 2025-08 to mid 2025-10 these operators deliver `ch:1:sloid:<n>` instead of the BPUIC (TL 100 % in August and September, 42 % in October; about 10.7 M events). The Gold stop key took the first 7 characters, so all these stops fell on one "stop" `ch:1:sl` abroad, and different stops of a trip at the same minute looked like copies. These events were also missing from the municipality rankings (RQ2) and caused the higher share abroad in 2025-08..10. Fixed in Gold on 2026-12-07 (stop number `85` + number with 5 digits, matches 99.99 %).
2. **Real duplicates** in the source: about 0.7 M completely identical copies at Transports Publics Genevois (all months, up to 4 copies), small numbers at other operators. Loaded once from the next rebuild on. Copies with a different measured delay (same vehicle where the circulation ID is filled, e.g. VBZ, Zugerland, PostAuto) are kept and reported here.

**After the rebuild (2026-12-08):** 0 completely identical stop events in Gold (117,344 copies removed in 2025-08..10 alone). 8.5 M keys of day, trip and stop still occur more than once (8.6 M extra rows, 0.73 %), but almost all with different scheduled times: trips that serve a stop twice (loops, turning points). Only 129,522 rows (0.01 %) share day, trip, stop and scheduled times; these are the copies with a different measured delay, kept on purpose.

**Status:** usable share reached; duplicates not reached in the source, handled in Gold.

### KR3 – Pipeline runs

Step Functions executions in prod, counted in CloudShell on 2026-12-07 (`aws stepfunctions list-executions` per state machine; command in [`sql/analysis/rq4_data_quality.sql`](../sql/analysis/rq4_data_quality.sql), note at the end). Prod runs on a schedule since 2026-11-22; Step Functions keeps finished executions for 90 days, so the history covers the whole prod period so far.

| State machine | Trigger | Period | Runs | Succeeded |
|---|---|---|---|---|
| `istdaten-sync` | daily | 2026-11-22 to 2026-12-07 | 17 | 17 |
| `loader` (weather) | daily | 2026-11-22 to 2026-12-07 | 16 | 16 |
| `silver-istdaten` | daily | 2026-11-27 to 2026-12-07 | 11 | 11 |
| `silver-weather` | after the loads | 2026-12-01 to 2026-12-07 | 8 | 8 |
| **Scheduled total** | | | **52** | **52 (100 %)** |
| `istdaten-archive` | manual backfill | 2026-11-26 | 1 | 1 |
| `weather-backfill` | manual backfill | since 2026-11-26 | 1 | still running (until about 2026-12-11) |

Every day of the period has its run, so no scheduled run was missed either. Limitation: the period is short (16 days), so the result shows that the pipeline works, not that it is reliable over months. Count again before the final report.

**Status:** reached (100 % ≥ 95 %).
