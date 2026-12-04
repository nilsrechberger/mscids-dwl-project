#!/usr/bin/env python3
"""Build the municipality -> district -> canton reference from the BFS register.

Reads the XLSX export of the official municipality register (the file the
``municipality`` loader stores under ``raw/municipality/``, sheet ``Daten``)
and writes one CSV row per municipality. The CSV is uploaded as an immutable
reference (``reference/municipality_districts/districts-v1.csv``) and read by
the Gold dimension ``dim_municipality``. Cantons without districts appear in
the register with one canton-wide district (e.g. ``900 Kt. Zug``).
"""

from __future__ import annotations

import argparse
import csv
from pathlib import Path

from openpyxl import load_workbook

FIELDS = [
    "gdenr",
    "municipality_name",
    "district_number",
    "district_name",
    "canton_abbreviation",
]
HEADER = {
    "Kanton": "canton_abbreviation",
    "Bezirks-nummer": "district_number",
    "Bezirksname": "district_name",
    "BFS Gde-nummer": "gdenr",
    "Gemeindename": "municipality_name",
}


def build_districts(xlsx_path: Path, output_path: Path) -> int:
    """Write the municipality reference as CSV and return the row count."""
    sheet = load_workbook(xlsx_path, read_only=True, data_only=True)["Daten"]
    rows = sheet.iter_rows(values_only=True)
    header = [str(cell).strip() if cell is not None else "" for cell in next(rows)]
    missing = [name for name in HEADER if name not in header]
    if missing:
        raise ValueError(f"Columns missing in sheet 'Daten': {missing}")
    index = {HEADER[name]: header.index(name) for name in HEADER}

    records: dict[int, dict[str, str]] = {}
    for row in rows:
        gdenr = row[index["gdenr"]]
        if gdenr is None or str(gdenr).strip() == "":
            continue
        number = int(str(gdenr))
        if number in records:
            raise ValueError(f"Duplicate BFS number {number}")
        records[number] = {
            "gdenr": str(number),
            "municipality_name": str(row[index["municipality_name"]]).strip(),
            "district_number": str(int(str(row[index["district_number"]]))),
            "district_name": str(row[index["district_name"]]).strip(),
            "canton_abbreviation": str(row[index["canton_abbreviation"]]).strip(),
        }

    output_path.parent.mkdir(parents=True, exist_ok=True)
    with output_path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=FIELDS)
        writer.writeheader()
        for number in sorted(records):
            writer.writerow(records[number])
    return len(records)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xlsx", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    print(
        {
            "municipalities": build_districts(args.xlsx, args.output),
            "output": str(args.output),
        }
    )


if __name__ == "__main__":
    main()
