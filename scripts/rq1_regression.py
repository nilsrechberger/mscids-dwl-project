"""RQ1 KR2: regression of hourly average delay on the weather.

Reads the export of query 5 in sql/analysis/rq1_weather.sql (one row per
operating date x hour x municipality x mode) and fits weighted least squares
models of the average delay of a cell:

  M1 (proposal KR2): precipitation (mm/h), mean wind speed at 10 m (per
     10 km/h, decision D2) and frost (< 0 degC), controlled for hour, weekday
     and mode.
  M2 (robustness): M1 plus snowfall (cm/h) and canton fixed effects.
  M3 (classes): precipitation class (light, rain vs. dry) and wind class
     (moderate, windy vs. calm) instead of the continuous values, plus frost
     and the same controls as M1.

Weights are the usable arrivals of the cell, so the models describe the
average arrival. Standard errors are clustered by municipality, because the
hours of one place are not independent.

Usage:
  python rq1_regression.py rq1_regression_input.csv [output_folder]

Writes rq1_regression.csv (weather terms of all models with effect, standard
error, 95 % CI and p-value) and rq1_regression_summary.txt (fit statistics and
the full statsmodels summaries) into the output folder (default: the folder of
the input file). Needs pandas and statsmodels.
"""

import sys
from pathlib import Path

import pandas as pd
import statsmodels.formula.api as smf

CONTROLS = "C(hour) + C(day_of_week) + C(mode)"

MODELS = {
    "M1": f"avg_delay_s ~ precipitation_mm + wind_10kmh + is_frost + {CONTROLS}",
    "M2": (
        f"avg_delay_s ~ precipitation_mm + wind_10kmh + is_frost + snowfall_cm"
        f" + {CONTROLS} + C(canton_abbreviation)"
    ),
    "M3": (
        f"avg_delay_s ~ C(precipitation_class, Treatment('dry'))"
        f" + C(wind_class, Treatment('calm')) + is_frost + {CONTROLS}"
    ),
}

WEATHER_TERMS = ("precipitation", "wind", "is_frost", "snowfall")

LABELS = {
    "precipitation_mm": "precipitation (per mm/h)",
    "wind_10kmh": "wind speed (per 10 km/h)",
    "is_frost": "frost (< 0 degC)",
    "snowfall_cm": "snowfall (per cm/h)",
    "C(precipitation_class, Treatment('dry'))[T.light]": "light rain 0.1-1 mm vs. dry",
    "C(precipitation_class, Treatment('dry'))[T.rain]": "rain >= 1 mm vs. dry",
    "C(wind_class, Treatment('calm'))[T.moderate]": "moderate wind 10-20 km/h vs. calm",
    "C(wind_class, Treatment('calm'))[T.windy]": "windy >= 20 km/h vs. calm",
}


def load(path: Path) -> pd.DataFrame:
    df = pd.read_csv(path)
    df["is_frost"] = df["is_frost"].astype(str).str.lower().eq("true").astype(int)
    df["wind_10kmh"] = df["wind_speed_10m_kmh"] / 10.0
    needed = [
        "avg_delay_s",
        "usable_arrivals",
        "precipitation_mm",
        "wind_10kmh",
        "snowfall_cm",
        "hour",
        "day_of_week",
        "mode",
        "gdenr",
        "canton_abbreviation",
        "precipitation_class",
        "wind_class",
    ]
    before = len(df)
    df = df.dropna(subset=needed)
    df = df[df["usable_arrivals"] > 0]
    if len(df) < before:
        print(f"Dropped {before - len(df)} rows with missing values.")
    return df.reset_index(drop=True)


def fit(df: pd.DataFrame, formula: str):
    return smf.wls(formula, data=df, weights=df["usable_arrivals"]).fit(
        cov_type="cluster", cov_kwds={"groups": df["gdenr"]}
    )


def main() -> None:
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    src = Path(sys.argv[1])
    out = Path(sys.argv[2]) if len(sys.argv) > 2 else src.parent
    out.mkdir(parents=True, exist_ok=True)

    df = load(src)
    print(
        f"{len(df):,} cells, {df['usable_arrivals'].sum():,} usable arrivals, "
        f"{df['gdenr'].nunique():,} municipalities, "
        f"{df['calendar_date'].nunique():,} days"
    )

    rows, texts = [], []
    for name, formula in MODELS.items():
        res = fit(df, formula)
        ci = res.conf_int()
        for term in res.params.index:
            if not any(w in term for w in WEATHER_TERMS):
                continue
            rows.append(
                {
                    "model": name,
                    "term": LABELS.get(term, term),
                    "effect_s": round(res.params[term], 2),
                    "std_error": round(res.bse[term], 2),
                    "ci95_low_s": round(ci.loc[term, 0], 2),
                    "ci95_high_s": round(ci.loc[term, 1], 2),
                    "p_value": res.pvalues[term],
                    "cells": int(res.nobs),
                    "r2": round(res.rsquared, 4),
                    "adj_r2": round(res.rsquared_adj, 4),
                }
            )
        texts.append(
            f"===== {name}: {formula}\n"
            f"cells {int(res.nobs):,}, R2 {res.rsquared:.4f}, "
            f"adj. R2 {res.rsquared_adj:.4f}, "
            f"clusters {df['gdenr'].nunique():,}\n\n{res.summary()}\n"
        )

    table = pd.DataFrame(rows)
    table["p_value"] = table["p_value"].map(lambda p: f"{p:.2e}")
    table.to_csv(out / "rq1_regression.csv", index=False)
    (out / "rq1_regression_summary.txt").write_text("\n\n".join(texts))

    with pd.option_context("display.width", 160, "display.max_columns", 20):
        print(table.to_string(index=False))
    print(
        f"\nWritten: {out / 'rq1_regression.csv'}, {out / 'rq1_regression_summary.txt'}"
    )


if __name__ == "__main__":
    main()
