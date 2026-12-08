# Tableau setup

How to connect Tableau Desktop to the Gold star schema in Athena, rebuild the data model and refresh the extract of `on_time_dashboard.twbx`. Values in `<...>` are account-specific; take them from the AWS handover, not from this file.

Tested with Tableau Desktop 2026.3 on macOS (German UI, workbook locale English (United Kingdom)).

## 1. Athena JDBC driver

1. Download the Athena JDBC **2.x** driver with the AWS SDK (`AthenaJDBC42-2.x.x.jar`) from the AWS documentation.
2. Copy the `.jar` to `~/Library/Tableau/Drivers` (Windows: `C:\Program Files\Tableau\Drivers`).
3. Restart Tableau.

## 2. Credentials

The HSLU account only has temporary SSO credentials. Tableau reads them from an AWS CLI profile.

1. Open the SSO portal (`https://<portal>.awsapps.com/start`, the URL needs `/start`), choose the account and the role, then **Access keys**.
2. Copy the **Option 2** block (profile with `aws_access_key_id`, `aws_secret_access_key`, `aws_session_token`) into `~/.aws/credentials`.
3. The keys expire after a few hours. Repeat step 2 before every extract refresh.

Never put keys into the repository, the workbook or a chat.

## 3. `athena.properties`

Tableau passes extra driver properties from a file named after the connector. The folder name depends on the UI language:

| UI language | Folder |
|---|---|
| English | `~/Documents/My Tableau Repository/Datasources/` |
| German | `~/Documents/Eigenes Tableau-Repository/Datenquellen/` |

A file in the wrong folder is silently ignored (the Tableau log in `Logs` / `Protokolle` shows which file is read).

`athena.properties`:

```
AwsCredentialsProviderClass=com.simba.athena.amazonaws.auth.profile.ProfileCredentialsProvider
AwsCredentialsProviderArguments=<profile name from ~/.aws/credentials>
Workgroup=mscids-dwl-<environment>
```

A `SessionToken` property is not read by the 2.x driver; use the profile provider above.

## 4. Connection

**Connect → To a Server → Amazon Athena**

| Field | Value |
|---|---|
| Server | `athena.us-east-1.amazonaws.com` |
| Port | `443` |
| S3 staging directory | `s3://mscids-dwl-data-<environment>-<account-id>/athena-results/` |
| Access Key ID / Secret Access Key | from the same portal window as step 2 |

Then choose the catalog `AwsDataCatalog` and the database `mscids_dwl_<environment>_gold`.

## 5. Data model

Relationships (not joins), fact table in the centre:

| Left | Right | Key |
|---|---|---|
| `fact_punctuality_hourly` | `dim_date` | `date_sk` |
| `fact_punctuality_hourly` | `dim_time` | `time_sk` |
| `fact_punctuality_hourly` | `dim_municipality` | `municipality_sk` |
| `fact_punctuality_hourly` | `dim_operator_mode` | `operator_mode_sk` |
| `fact_punctuality_hourly` | `dim_weather` | `weather_sk` |
| `dim_municipality` | `Communes_G1` (shapefile) | `gdenr` = `GDENR` |
| `dim_municipality` | `Districts_G1` (shapefile) | `district_number` = `BEZNR` |

When adding the second shapefile, drop it between the existing boxes, not onto `Communes_G1`, otherwise Tableau creates a join.

### Boundaries (maps)

- Source: BFS, *Historized boundaries G1, state 1 January 2026*, shapefile in LV95 (EPSG 2056). Tableau reprojects shapefiles, GeoJSON in LV95 is not supported.
- Keep the folder `tableau/geodata/Historized_boundaries_G1_20260101_2056.shp/` next to the workbook; moving it breaks the maps.
- The boundaries are not in the repository (size, BFS terms). Download them from the BFS website.

## 6. Calculated fields

| Field | Formula |
|---|---|
| Punctuality % | `SUM([Punctual Arrivals]) / SUM([Usable Arrivals])` |
| Cancellation rate % | `SUM([Cancelled Events]) / SUM([Stop Events])` |
| Avg. delay (s) | `SUM([Sum Arrival Delay Seconds]) / SUM([Usable Arrivals])` |
| Punctuality % (min. 500 arrivals) | `IF SUM([Usable Arrivals]) >= 500 THEN [Punctuality %] END` |
| Weekday | `STR([Day Of Week]) + " " + LEFT([Day Name], 3)` |
| Domestic | `[Municipality Sk] <> -1` |
| Domestic with hour | `[Municipality Sk] <> -1 AND [Time Sk] <> -1` |
| Domestic with weather | `[Municipality Sk] <> -1 AND [Weather Sk] <> -1` |

Ratios are always computed from summed counts, never averaged over rows. Every KPI sheet filters on one of the `Domestic` fields (stops abroad have `municipality_sk = -1`, see [`gold_star_schema.md`](gold_star_schema.md)).

Control value: **Control punctuality** must match the punctual share (`punctual / usable`) of the check query at the end of [`sql/gold/fact_punctuality_hourly.sql`](../sql/gold/fact_punctuality_hourly.sql).

## 7. Sheets and dashboards

| Sheet | Content |
|---|---|
| Control punctuality | overall punctuality (control value) |
| BI3 Hour x weekday | heatmap punctuality by hour and weekday |
| BI4 Transport modes | punctuality, cancellation rate and volume per mode |
| BI4 Top 20 operators | 20 largest operators by stop events |
| BI2 Precipitation / Wind / Snow and frost | punctuality and delay by weather class |
| BI1 Municipalities / Districts | rankings (min. 500 usable arrivals) |
| BI1 Cantons map / Municipalities map / Districts map | filled maps |
| BI5 Weekly trend | punctuality and cancellation rate per ISO week and mode |

Dashboards (1366 × 768): *Where is public transport late*, *When is public transport late*, *Weather and punctuality*.

## 8. Extract and refresh

The workbook uses an extract, so the `.twbx` opens without AWS access.

1. Refresh the credentials (step 2).
2. **Data → fact_punctuality_hourly… → Extract → Refresh**.
3. Save the workbook (`Cmd+S`).

## 9. Switching from test to prod

1. `Workgroup=mscids-dwl-prod` in `athena.properties`.
2. **Data → Edit Data Source**: S3 staging directory of the prod bucket, database `mscids_dwl_prod_gold`.
3. If Tableau asks, replace the tables with the same-named prod tables; relationships and fields stay.
4. Refresh the extract and compare the control value with the prod check query.
