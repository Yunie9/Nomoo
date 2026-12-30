"""Print observations and ⌘-clickable paths. 打印观测摘要和可按住 ⌘ 点击的路径。"""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def exposure_minutes(record):
    return record["frames"] * record["seconds"] / 60


def main():
    data = (ROOT / "observations.json").read_text(encoding="utf-8")
    records = json.loads(data)
    print("✦  NIGHT LOG   /   07   ·   模拟观测\n")
    for row in records:
        print(f'{row["time"]}   {row["id"]}   {exposure_minutes(row):4g} min   {row["target"]}')
    print(f"\nTotal exposure · 总曝光 {sum(map(exposure_minutes, records)):g} min")
    print("\n⌘-click a path · 按住 ⌘ 点击以下路径\n")
    chinese = ROOT.parent / "docs" / "zh-CN" / "demo"
    for path in (
        ROOT / "README.md", chinese / "README.md",
        ROOT / "night.html", chinese / "night.html",
        ROOT / "observations.json", ROOT / "report.py:8",
        ROOT / "observing-notes.txt", chinese / "观测手记.txt",
        ROOT / "Exposure.swift:15", ROOT / "report.py:16",
    ):
        print(path)


if __name__ == "__main__":
    main()
