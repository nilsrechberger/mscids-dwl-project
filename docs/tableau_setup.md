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
3. The keys expire after about one hour. Repeat step 2 right before every extract refresh; an expired key stops the refresh with an error.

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
UseResultsetStreaming=1
```

`UseResultsetStreaming=1` reads query results as a stream instead of page by page, which speeds up the extract refresh.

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

The workbook reads the two Gold marts for Tableau, not the hourly fact (see [`sql/gold/fact_tableau_marts.sql`](../sql/gold/fact_tableau_marts.sql) and decision D6 in [`gold_star_schema.md`](gold_star_schema.md)). A full extract of `fact_punctuality_hourly` took too long and failed when the credentials expired; the marts hold the same counts at a coarser grain.

| Mart | Grain | Used by |
|---|---|---|
| `fact_punctuality_daily` | date × municipality × operator/mode (`time_sk` and `weather_sk` = −1) | BI1, BI4, BI5, Control punctuality |
| `fact_punctuality_hour_weather` | date × hour × operator/mode × precipitation class, wind class, frost, snow (Swiss stops only) | BI2, BI3 |

Relationships (not joins). Both marts are base tables of one data source and share the dimensions:

| Left | Right | Key |
|---|---|---|
| `fact_punctuality_daily` | `dim_date` | `date_sk` |
| `fact_punctuality_daily` | `dim_time` | `time_sk` |
| `fact_punctuality_daily` | `dim_municipality` | `municipality_sk` |
| `fact_punctuality_daily` | `dim_operator_mode` | `operator_mode_sk` |
| `fact_punctuality_hour_weather` | `dim_date` | `date_sk` |
| `fact_punctuality_hour_weather` | `dim_time` | `time_sk` |
| `fact_punctuality_hour_weather` | `dim_operator_mode` | `operator_mode_sk` |
| `dim_municipality` | `Communes_G1` (shapefile) | `gdenr` = `GDENR` |
| `dim_municipality` | `Districts_G1` (shapefile) | `district_number` = `BEZNR` |

`dim_weather` is not in the data source: the weather classes are columns of `fact_punctuality_hour_weather`. In the workbook the daily mart still shows under its old object name `fact_punctuality_hourly`, because the table was swapped in the XML; the object points to `fact_punctuality_daily`.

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
| Domestic with weather | `[Municipality Sk] <> -1 AND [Weather Sk] <> -1` (not used with the marts) |
| Punctuality % (hourly) | `SUM([Punctual Arrivals (fact_punctuality_hour_weather)]) / SUM([Usable Arrivals (fact_punctuality_hour_weather)])` |
| Avg. delay (s) (hourly) | `SUM([Sum Arrival Delay Seconds (fact_punctuality_hour_weather)]) / SUM([Usable Arrivals (fact_punctuality_hour_weather)])` |

Ratios are always computed from summed counts, never averaged over rows. Sheets on the daily mart filter on `Domestic` (stops abroad have `municipality_sk = -1`, see [`gold_star_schema.md`](gold_star_schema.md)). The hour-weather mart holds Swiss stops only and uses the `(hourly)` fields; BI3 excludes the hour label `unknown`.

Control value: **Control punctuality** must match the punctual share (`punctual / usable`) of the totals check (step 5) in [`sql/gold/fact_tableau_marts.sql`](../sql/gold/fact_tableau_marts.sql).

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
2. **Data → <data source> → Extract → Refresh**. The refresh only starts when a worksheet is open; after starting it on the data source page, click a worksheet tab. It takes a few minutes.
3. Check the control value (section 6), then save the workbook (`Cmd+S`).

When the marts are refilled in Athena (e.g. after the weather backfill), refresh the extract the same way.

## 9. Switching from test to prod

1. `Workgroup=mscids-dwl-prod` in `athena.properties`.
2. **Data → Edit Data Source**: S3 staging directory of the prod bucket, database `mscids_dwl_prod_gold`.
3. If Tableau asks, replace the tables with the same-named prod tables; relationships and fields stay. Dragging a new table onto an existing one can break the relationships; if that happens, close without saving and replace the database name in the `.twb` instead (the `.twbx` is a zip with the `.twb` and the extract).
4. Refresh the extract and compare the control value with the totals check of the marts on prod.
