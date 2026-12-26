"""Pair full-map benchmark files by layout and deal, including both payouts."""
import argparse
import csv
import json
import math
import re
from collections import defaultdict
from pathlib import Path
from typing import NamedTuple


class Pair(NamedTuple):
    batch: str
    mode: str
    key: str
    seed: int
    old: int
    new: int
    different: int
    paid_old: int | None
    paid_new: int | None
    bonus_old: int | None
    bonus_new: int | None


def records(path):
    data = json.loads(Path(path).read_text(encoding="utf-8-sig"))
    if not data:
        raise ValueError(f"Empty results in {path}")
    for key, games in data.items():
        if not re.fullmatch(r"[cg]?[0-9]+", key) or not games:
            raise ValueError(f"Invalid layout in {path}")
        for game in games:
            if (type(game["left"]) is not int or game["left"] < 0 or game["left"] % 3
                    or type(game["id"]) is not int or game.get("miss") or not game["tape"]):
                raise ValueError(f"Invalid game in {path} on {key}")
            yield (key, game["id"]), game


def indexed(path):
    result = {}
    for key, game in records(path):
        if key in result:
            raise ValueError(f"Duplicate game {key} in {path}")
        result[key] = game
    return result


def paired(files):
    seen = set()
    for batch, old, new in files:
        if not re.fullmatch(r"[A-Za-z0-9_-]+", batch):
            raise ValueError(f"Invalid batch {batch}")
        base, test = indexed(old), indexed(new)
        if base.keys() != test.keys():
            raise ValueError(f"Different deals in {old} and {new}")
        for k, a in base.items():
            if k in seen:
                raise ValueError(f"Repeated layout and deal {k}")
            seen.add(k)
            key, seed = k
            mode = {"c": "变色", "g": "闪电"}.get(key[0], "普通")
            b = test[k]
            yield Pair(batch, mode, key, seed, a["left"], b["left"],
                       int(a["tape"] != b["tape"]), a.get("paid"), b.get("paid"),
                       a.get("bonus"), b.get("bonus"))


def summarize(rows):
    n = len(rows)
    old = sum(a.old == 0 for a in rows)
    new = sum(a.new == 0 for a in rows)
    won = sum(a.old > 0 == a.new for a in rows)
    lost = sum(a.new > 0 == a.old for a in rows)
    # Layouts are fixed. Estimate the sampling variance of the difference
    # within each layout using paired indicators that are -1, 0 or 1.
    strata = defaultdict(list)
    for a in rows:
        strata[a.key].append(int(a.new == 0) - int(a.old == 0))
    delta = 100 * (new - old) / n
    low = high = None
    if all(len(v) > 1 for v in strata.values()):
        variance = sum((len(v) * sum(x * x for x in v) - sum(v) ** 2) / (len(v) - 1)
                       for v in strata.values()) / n ** 2
        half = 196 * math.sqrt(variance)
        low, high = round(delta - half, 2), round(delta + half, 2)
    return [n, old, new, round(100 * old / n, 2), round(100 * new / n, 2),
            round(delta, 2), won, lost, low, high, sum(a.different for a in rows)]


def tables(rows):
    for batch in [*dict.fromkeys(a.batch for a in rows), "合计"]:
        games = [a for a in rows if batch == "合计" or a.batch == batch]
        for mode in ("普通", "变色", "闪电"):
            group = [a for a in games if a.mode == mode]
            if not group:
                continue
            for key in dict.fromkeys(a.key for a in group):
                yield [batch, mode, key, *summarize([a for a in group if a.key == key])]
            yield [batch, mode, "合计", *summarize(group)]
        yield [batch, "全部", "合计", *summarize(games)]


def write(path, headings, rows):
    with open(path, "x", newline="", encoding="utf-8-sig") as out:
        writer = csv.writer(out)
        writer.writerow(headings.split())
        writer.writerows(rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pair", nargs=3, metavar=("BATCH", "OLD", "NEW"),
                        action="append", required=True)
    parser.add_argument("--out", help="Prefix for the two optional CSV files")
    args = parser.parse_args()
    rows = list(paired(args.pair))
    summary = list(tables(rows))
    for batch, mode, key, n, old, new, p, q, delta, won, lost, low, high, _ in summary:
        if batch == "合计":
            bounds = f" [{low:+.2f}, {high:+.2f}]" if low is not None else ""
            print(f"{mode} {key} {old}/{n} → {new}/{n} ({p:.2f}% → {q:.2f}%) "
                  f"{delta:+.2f} pp{bounds} (+{won}, -{lost})")
    if args.out:
        detail, totals = args.out + "-pairs.csv", args.out + "-by-map.csv"
        if Path(detail).exists() or Path(totals).exists():
            raise FileExistsError(args.out)
        write(detail, "批次 模式 布局 发牌编号 旧剩余 新剩余 走法改变 旧领奖前剩余 新领奖前剩余 旧奖励移除 新奖励移除", rows)
        write(totals, "批次 模式 布局 开局 旧胜 新胜 旧胜率百分数 新胜率百分数 变化百分点 败转胜 胜转败 "
              "区间下限 区间上限 走法改变局数", summary)


if __name__ == "__main__":
    main()
