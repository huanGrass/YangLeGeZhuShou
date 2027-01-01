"""Small deterministic checks for paired simulations, without map fixtures."""
import json
import tempfile
import unittest
from pathlib import Path

from compare import paired, summarize


class PairingTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.game = dict(id=1, previous=11, known=41, learnedAt=35, historyHash="a" * 64,
                         snapshot="repeat", tape=[2, 1, 0], prompts=3, left=3)
        self.base = self.record("old", self.game)

    def record(self, name, *games):
        path = self.folder / (name + ".json")
        path.write_text(json.dumps({"231": games}), encoding="utf-8")
        return path

    def test_pairing_requires_identical_rules_history_and_deals(self):
        for field, value in dict(items=[], mix="balanced16", auto=True, snapshot="first", fixture="d" * 64,
                                 discoveryOrder=True, previous=12, known=44, learnedAt=36, historyHash="b" * 64,
                                 id=2, prompts=0).items():
            with self.subTest(field=field), self.assertRaises(ValueError):
                other = self.record("new", {**self.game, field: value})
                list(paired([("A", self.base, other)]))
        duplicate = self.record("dup", self.game, self.game)
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            list(paired([("A", duplicate, duplicate)]))
        win = self.record("win", dict(self.game, left=0, unconfirmed=True))
        with self.assertRaisesRegex(ValueError, "Invalid game"):
            list(paired([("A", self.base, win)]))

    def test_supply_comparison_is_explicit_and_paired(self):
        game = dict(snapshot="single", id=31, tape=[2, 1, 0], left=3)
        full = self.record("full", game)
        plain = self.record("plain", dict(game, withoutSupply=True))
        pair = [("A", plain, full)]
        with self.assertRaisesRegex(ValueError, "Different supply"):
            list(paired(pair))
        self.assertEqual(len(list(paired(pair, compare_supply=True))), 1)
        for a, b in [(full, plain), (full, full), (plain, plain)]:
            with self.assertRaisesRegex(ValueError, "Expected layout"):
                list(paired([("A", a, b)], compare_supply=True))
        other = self.record("mixed", dict(game, mix="balanced16"))
        with self.assertRaisesRegex(ValueError, "trial settings"):
            list(paired([("A", plain, other)], compare_supply=True))

    def test_deals_use_the_low_32_bits(self):
        same = self.record("same", dict(self.game, id=1 + 2**32))
        with self.assertRaisesRegex(ValueError, "Repeated layout"):
            list(paired([("A", self.base, self.base), ("B", same, same)]))
        prior = self.record("prior", dict(self.game, previous=1 + 2**32))
        with self.assertRaisesRegex(ValueError, "Invalid game"):
            list(paired([("A", prior, prior)]))

    def test_repeated_history_is_one_cluster(self):
        old = [dict(self.game, id=i, previous=p)
               for i, p in enumerate([11, 11 + 2**32, 12, 12], 1)]
        new = [dict(old[0], left=0), dict(old[1], left=0), old[2],
               dict(old[3], prompts=2, unconfirmed=True)]
        rows = list(paired([("A", self.record("a", *old), self.record("b", *reversed(new)))]))
        # The two independent histories gain two and zero wins. Across
        # four games that yields an estimated standard error of 50 pp.
        result = summarize(rows)
        self.assertEqual(result[:10], [4, 0, 2, 0, 50, 50, 2, 0, -48, 148])
        self.assertEqual(result[-4:], [3, 2.75, 0, 1])
        self.assertEqual(summarize(rows[:2])[8:10], [None, None])


if __name__ == "__main__":
    unittest.main()
