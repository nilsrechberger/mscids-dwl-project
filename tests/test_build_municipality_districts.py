"""Tests for the municipality -> district -> canton reference."""

import csv
from pathlib import Path

import pytest
from openpyxl import Workbook

from scripts.build_municipality_districts import build_districts

HEADER = [
    "Hist.-Nummer",
    "Kanton",
    "Bezirks-nummer",
    "Bezirksname",
    "BFS Gde-nummer",
    "Gemeindename",
    "Datum der Aufnahme",
]


def _write_register(path: Path, rows: list[list[object]]) -> None:
    workbook = Workbook()
    sheet = workbook.active
    assert sheet is not None
    sheet.title = "Daten"
    sheet.append(HEADER)
    for row in rows:
        sheet.append(row)
    workbook.create_sheet("Metadaten")
    workbook.save(path)


def test_build_districts(tmp_path: Path) -> None:
    xlsx = tmp_path / "register.xlsx"
    output = tmp_path / "districts.csv"
    _write_register(
        xlsx,
        [
            [15582, "LU", 316, "Entlebuch", 1007, "Romoos", "2013-01-01"],
            [11742, "ZH", 101, "Affoltern", 2, "Affoltern am Albis", "1848-09-12"],
            [10000, "ZG", 900, "Kt. Zug", 1711, "Zug", "1848-09-12"],
            [None, None, None, None, None, None, None],
        ],
    )

    assert build_districts(xlsx, output) == 3
    with output.open(encoding="utf-8") as handle:
        rows = list(csv.DictReader(handle))
    assert [row["gdenr"] for row in rows] == ["2", "1007", "1711"]
    assert rows[1] == {
        "gdenr": "1007",
        "municipality_name": "Romoos",
        "district_number": "316",
        "district_name": "Entlebuch",
        "canton_abbreviation": "LU",
    }
    assert rows[2]["district_name"] == "Kt. Zug"


def test_build_districts_rejects_duplicates(tmp_path: Path) -> None:
    xlsx = tmp_path / "register.xlsx"
    _write_register(
        xlsx,
        [
            [1, "ZH", 101, "Affoltern", 2, "Affoltern am Albis", "1848-09-12"],
            [2, "ZH", 101, "Affoltern", 2, "Affoltern am Albis", "1848-09-12"],
        ],
    )
    with pytest.raises(ValueError, match="Duplicate BFS number 2"):
        build_districts(xlsx, tmp_path / "out.csv")
