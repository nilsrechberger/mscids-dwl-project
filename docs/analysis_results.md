# Analysis results (RQ1–RQ4)

Results of the research questions on the prod Gold layer (`mscids_dwl_prod_gold`, see [gold_star_schema.md](gold_star_schema.md)). The queries are in [`sql/analysis/`](../sql/analysis); the result tables were saved as CSV outside the repository (project folder `analysis/`).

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
