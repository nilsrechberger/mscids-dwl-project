# Analysis results (RQ1–RQ4)

Results of the research questions on the prod Gold layer (`mscids_dwl_prod_gold`, see [gold_star_schema.md](gold_star_schema.md)). The queries are in [`sql/analysis/`](../sql/analysis); the result tables were saved as CSV outside the repository (project folder `analysis/`).

> **Note (2026-12-07):** RQ4 found that about 10.7 M events of TL, MBC and VMCV (2025-08 to mid 2025-10) were counted as abroad, and about 0.7 M identical duplicates (TPG). Gold is fixed and will be rebuilt around 2026-12-12; the numbers of RQ2–RQ4 below are from before the fix and will be updated after the rebuild.

**Data basis for all results:** operating days 2025-08-01 to 2026-12-06, 1.17 billion stop events without pass-through stops. Stops abroad (`municipality_sk = -1`) are excluded from every KPI. Punctual = arrival less than 180 s late among the arrivals with a usable, measured delay; early arrivals count as punctual. Average delay is given raw and with early arrivals set to 0 (D3).

## RQ2 – Least punctual municipalities and stability over time

**Question:** In which municipalities is public transport least punctual, and does this stay the same over time?
**Queries:** [`sql/analysis/rq2_rankings.sql`](../sql/analysis/rq2_rankings.sql) (run 2026-12-07).

### KR1 – Punctuality per municipality

- 2,049 of the 2,055 municipalities with a stop reach the threshold of 500 usable arrivals (smallest: 844). Over 16 months the threshold removes almost nothing.
- Punctuality ranges from 43.1 % (Eisten VS) to 99.6 % (Olsberg AG), median 88.1 %; median average delay 82.6 s.
- Result table: `rq2_municipalities.csv` (rank, punctuality, both average delays, cancellation rate, share of usable arrivals).

**Status:** reached.

### KR2 – Top and bottom 20, stability

- The bottom 20 are mostly mountain and rural areas: 7 in Valais (5 of them in the district of Visp: Saas valley, Stalden, Visperterminen), 4 in Fribourg, 3 in Bern, 2 in Graubünden. The top 20 lie in the Mittelland and the agglomerations: 7 in Bern, 4 each in Zurich and Basel-Landschaft, 3 in Aargau. Table: `rq2_top_bottom20.csv`.
- Halves: 2025-08-01 to 2026-04-03 and 2026-04-04 to 2026-12-06. 2,032 municipalities have at least 500 usable arrivals in both halves.
- Spearman's ρ between the halves: **0.906** for punctuality and **0.918** for the average delay (`rq2_ranking_stability.csv`).

**Status:** reached (ρ ≥ 0.7). Where punctuality is poor, it stays poor.

### District level

144 districts (cantons without districts appear as one unit, e.g. `Kt. Nidwalden`). Table: `rq2_districts.csv`.

- Punctuality ranges from 75.1 % (Lugano TI) to 95.5 % (Kt. Obwalden), median 87.0 %.
- Least punctual: Lugano, Visp, Hérens, Viamala, Kt. Nidwalden, La Glâne, Moesa, Luzern-Stadt, La Gruyère, Kt. Neuchâtel. Two types of hotspot appear: mountain valleys with long bus lines (Visp, Hérens, Viamala, Moesa) and urban centres with heavy road traffic (Lugano, Luzern-Stadt).
- Most punctual: Kt. Obwalden, Waldenburg, Andelfingen, Sissach, Thal, Emmental, Meilen, Entremont, Dorneck, Horgen.
- Spearman's ρ between the halves (average ranks): **0.883**, so the district ranking is stable too.

### Plausibility checks

- **Eisten (rank 1):** a single operator and mode (PostAuto, bus), 96.9 % of arrivals usable. The raw and the clipped average delay are almost equal (240.0 / 240.4 s), so buses are late, not early. The delay is present in all 17 months (204–294 s) and is highest in summer (August 2025 294 s, June–October 2026 245–272 s). Along the Saas valley line the delay is highest in the lower and middle valley (Staldenried 232 s, Stalden 181 s, Saas-Balen 183 s) and lower at the top (Saas-Grund 91 s, Saas-Fee 59 s). A structural hotspot, not a data error.
- **Ligerz (rank 2,035, 98.7 % punctual):** PostAuto buses arrive about 2–3 minutes early on average (raw −167 s), while late arrivals are only slightly late (clipped 16 s). This shows why both averages are reported: the punctuality rate does not penalise early arrivals.

### Limitations (for RQ4)

- Some municipalities and districts rank on a thin share of usable arrivals: Zielebach (rank 4) 39 %, district of Emmental 20.8 % (operator Busland AG with 2 % usable, section 7 of the Gold design).
- Ligerz: usable arrivals drop from about 1,100 to 133 per month in September–October 2026; Verkehrsbetriebe Biel have no usable arrivals there from April 2026. No train events are assigned to Ligerz (open: check the stop assignment in `dim_stop`).

## RQ3 – Time patterns of delays and cancellations

**Question:** When do delays and cancellations peak: by hour, weekday and transport mode?
**Queries:** [`sql/analysis/rq3_time_patterns.sql`](../sql/analysis/rq3_time_patterns.sql) (run 2026-12-07). The hour is the scheduled arrival hour (else departure); rush hours are the hours starting at 6, 7, 8, 16, 17 and 18.

### KR1 – Hour × weekday and mode

- All 168 hour × weekday combinations are filled (`rq3_hour_weekday.csv`).
- **The evening peak dominates.** Punctuality by hour (all days) drops from 86–89 % during the day to 84.2 % at 15:00, 79.3 % at 16:00, **74.7 % at 17:00** and 82.9 % at 18:00. The morning peak is much milder (06:00 93.5 %, 07:00 88.4 %, 08:00 86.9 %). The four least punctual cells are Monday to Thursday at 17:00 (68.9–73.0 %, average delay 141–161 s).
- Most punctual are the early mornings and weekend mornings (05:00–07:00, 95–96 %).
- By weekday: Tuesday to Friday 85.1–85.5 %, Monday 87.4 %, Saturday 88.6 %, Sunday 91.4 %.
- Night hours 01:00–02:00 are less punctual (83–85 %) and have the highest cancellation rates (Monday and Tuesday 02:00–03:00, 4.0–5.4 %), on small volumes (night services, probably construction work).
- By mode (`rq3_mode.csv`):

| Mode | Stop events | Punctuality | Avg. delay (raw / ≥ 0) | Cancellation rate | Usable |
|---|---|---|---|---|---|
| Train | 78.9 M | 93.8 % | 50 / 60 s | 2.41 % | 85.7 % |
| Tram | 116.3 M | 90.6 % | 69 / 76 s | 1.54 % | 90.8 % |
| Bus | 935.6 M | 85.6 % | 92 / 99 s | 0.48 % | 87.0 % |
| Other: Metro | 1.8 M | 93.8 % | 74 / 77 s | 0.12 % | 85.8 % |
| Other: Rack railway | 0.8 M | 95.0 % | −14 / 38 s | 0.46 % | 45.2 % |
| Other: Boat | 0.4 M | 62.7 % | 176 / 184 s | 6.38 % | 32.3 % |
| Other: Unknown | 0.01 M | 82.6 % | 207 / 215 s | 48.87 % | 38.7 % |

Buses carry 82 % of all stop events and are the least punctual of the main modes; trains are the most punctual but have the highest cancellation rate of the main modes. Boats look poor, but only a third of their arrivals have a usable delay (RQ4).

**Status:** reached.

### KR2 – Rush hours vs. other hours

Unit of analysis is the operating day: per day the average delay in rush hours minus the other hours, then the mean over the days with a 95 % confidence interval (`rq3_rush_hour.csv`). An event-level CI would be far too narrow, because delays of one day are not independent.

| Days | n | Rush hours | Other hours | Difference (95 % CI) | Punctuality difference | Days with rush worse |
|---|---|---|---|---|---|---|
| Mon–Fri | 351 | 104.0 s | 81.1 s | **+22.9 s (21.1 to 24.7)** | −5.4 pp | 89.2 % |
| Sat–Sun | 142 | 71.5 s | 73.5 s | −2.0 s (−3.3 to −0.8) | +0.5 pp | 38.7 % |
| All days | 493 | 94.7 s | 78.9 s | +15.7 s (14.1 to 17.4) | −3.7 pp | 74.6 % |

On working days the rush hours are clearly and significantly worse (about 23 s more average delay and 5.4 percentage points less punctuality, on almost nine of ten days). On weekends the effect disappears. Practically, the effect comes mainly from the evening peak (16:00–18:00), not from the morning. Cancellation rate per mode: see the table above.

**Status:** reached.

## RQ4 – Data quality

**Question:** How far can RQ1–RQ3 be trusted?
**Queries:** [`sql/analysis/rq4_data_quality.sql`](../sql/analysis/rq4_data_quality.sql) (run 2026-12-07, before the Gold fix of the same day; to be run again after the full rebuild).

### KR1 – Stops assigned to a municipality

Of the stops in the Swiss network (BPUIC prefix 85) that occur in the facts, 24,278 of 24,516 (**99.0 %**) are assigned to a Swiss municipality, with 99.4 % of their stop events. The rest are 178 stops in Liechtenstein and the enclaves (out of scope by design) and 60 stops without municipality; without Liechtenstein and the enclaves the share is 99.75 %. `rq4_stop_assignment.csv`.

**Status:** reached.

### KR2 – Usable measured delays

Expected arrivals = stop events with a scheduled arrival, not cancelled and not a pass-through (first stops and cancelled stops cannot have a measured arrival). Swiss municipalities only.

- **Overall: 93.4 %** of expected arrivals have a usable, measured delay (≥ 85 %: reached).
- By mode: Tram 96.6 %, Train 96.2 %, Bus 92.8 %, Metro 92.3 %; below 85 %: Boat 62.2 %, Rack railway 58.3 % (`rq4_usable_mode_operator.csv`).
- By operator: 72 of 203 operators are below 85 %, but they carry only 5.9 % of the expected arrivals. The largest are VB St. Gallen 54 %, BOGG Olten 67 %, Busbetrieb Aarau 63 %, Busland 2.9 %, Aargau Verkehr 68 %, Regiobus Gossau 43 % and Regionalbus Lenzburg 66 %; three boat operators (Lake Lucerne, two BLS units) have no measured arrival at all.
- By municipality: median 97.0 %, but 215 of 2,055 municipalities are below 85 % and 46 below 50 % (7.3 % of the expected arrivals). They cluster where the weak bus operators run: Emmental (30 municipalities), Lenzburg, Olten, Gösgen, Zofingen, Morges (`rq4_usable_municipality.csv`). Rankings of these municipalities (RQ2) rest on a part of the traffic only.

**Duplicates.** A key of operating day, trip and stop occurs more than once for 9.8 M keys (19.4 M extra rows, 1.66 %); with the same scheduled times as well for 1.96 M extra rows (0.17 %). Gold equals Silver row for row in every month, so nothing comes from the Gold build. Two causes:

1. **SLOID in the BPUIC field** (most "duplicates" of TL, MBC, VMCV): from 2025-08 to mid 2025-10 these operators deliver `ch:1:sloid:<n>` instead of the BPUIC (TL 100 % in August and September, 42 % in October; about 10.7 M events). The Gold stop key took the first 7 characters, so all these stops fell on one "stop" `ch:1:sl` abroad, and different stops of a trip at the same minute looked like copies. These events were also missing from the municipality rankings (RQ2) and caused the higher share abroad in 2025-08..10. Fixed in Gold on 2026-12-07 (stop number `85` + number with 5 digits, matches 99.99 %).
2. **Real duplicates** in the source: about 0.7 M completely identical copies at Transports Publics Genevois (all months, up to 4 copies), small numbers at other operators. Loaded once from the next rebuild on. Copies with a different measured delay (same vehicle where the circulation ID is filled, e.g. VBZ, Zugerland, PostAuto) are kept and reported here.

**Status:** usable share reached; duplicates not reached in the source, handled in Gold (numbers after the rebuild follow).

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
