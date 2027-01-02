import json
from contextlib import closing
from pathlib import Path
import sqlite3
import tempfile
import unittest

from data_pipeline import package, sha256, validate
from query_contract import search


class DataContractTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name) / "test.db"
        with closing(sqlite3.connect(self.path)) as db:
            db.executescript('''
                CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋, tokenize='unicode61 remove_diacritics 0');
                CREATE VIRTUAL TABLE info USING fts5(簡稱, 語言);
                CREATE VIRTUAL TABLE mcpdict USING fts5(漢字);
                INSERT INTO info VALUES ('普通話', '普通話');
                INSERT INTO mcpdict VALUES ('中');
            ''')
            db.executemany("INSERT INTO langs VALUES (?, ?, ?, ?)", [
                ("中 忠", "普通話", "zhong1", "中心"),
                ("中 仲", "普通話", "zhong4", "命中"),
                ("中", "測試方言", "tung1", "測試"),
                ("𰻞", "測試方言", "biang", "擴展字"),
            ])
            db.commit()

    def test_character_group_and_exact_language(self):
        rows = search(self.path, "中", language="普通話")
        self.assertEqual([x["讀音"] for x in rows], ["zhong1", "zhong4"])
        self.assertEqual([x["字組"] for x in rows], ["中", "中"])
        self.assertEqual(search(self.path, "zhong1", mode="pronunciation")[0]["字組"], "中 忠")
        self.assertEqual(search(self.path, "中", language="普通話' OR 1=1 --"), [])

    def test_unicode_and_multi_character(self):
        self.assertEqual(search(self.path, "U+4E2D"), search(self.path, "中"))
        self.assertEqual(len(search(self.path, "中𰻞")), 4)
        self.assertEqual(len(search(self.path, "𰻞")), 1)

    def test_literal_notes_and_keyboard_g(self):
        with closing(sqlite3.connect(self.path)) as db:
            db.executemany("INSERT INTO langs VALUES (?, ?, ?, ?)", [
                ("徛", "蘇州東村", "dʑi4", "供幼儿站立的高木桶"),
                ("甲", "吳", "aɡe", "車站"),
                ("乙", "吳", "ge", "a%_b"),
                ("丙", "吳", "ɡe", "a12b"),
            ])
            db.commit()
        self.assertEqual([r["字組"] for r in search(self.path, "站", "note")], ["徛", "甲"])
        self.assertEqual(search(self.path, "站 供", "note")[0]["字組"], "徛")
        self.assertEqual([r["字組"] for r in search(self.path, "%_", "note")], ["乙"])
        for term in ["g", "ge", "ɡ", "ɡe"]:
            rows = search(self.path, term, "pronunciation", language="吳")
            self.assertEqual([r["讀音"] for r in rows], ["ge", "ɡe", "aɡe"])

    def test_historical_annotations_and_canonical_accents(self):
        with closing(sqlite3.connect(self.path)) as db:
            db.executemany("INSERT INTO langs VALUES (?, ?, ?, ?)", [
                ("㔃", "西儒耳目資", "tsyɛʔ7", "çiue\u0306"),
                ("㐁", "廣韻", "/".join(["thomh", "thomH"] + ["x"] * 16 +
                                    ["透開一覃去", "咸攝", "咸開一去勘透", "去聲53勘", "去声28勘", "他紺切"]), "舌出"),
                ("手", "鄭張上古", "hljuʔ〚書九{切}手{聲}幽2〛", "手足"),
                ("甲", "西儒耳目資", "ma\u0306", "異讀"),
                ("乙", "白－沙上古", "mə．rˤək (dialect)", ""),
            ])
            db.commit()
        self.assertEqual(search(self.path, "çiuĕ", "note")[0]["字組"], "㔃")
        self.assertEqual(search(self.path, "開一去 舌", "note")[0]["字組"], "㐁")
        self.assertEqual(search(self.path, "他紺", "pronunciation")[0]["字組"], "㐁")
        self.assertEqual(search(self.path, "thomH", "pronunciation"), [])
        self.assertEqual(search(self.path, "幽2 足", "note")[0]["字組"], "手")
        self.assertEqual(search(self.path, "dialect", "note")[0]["字組"], "乙")
        self.assertEqual(search(self.path, "hljuʔ", "note"), [])
        self.assertEqual(search(self.path, "mă", "pronunciation")[0]["字組"], "甲")

    def test_mixed_codes_boxes_and_tone_digits(self):
        with closing(sqlite3.connect(self.path)) as db:
            db.execute("INSERT INTO langs VALUES ('□ 甲', '吳', 'ɡe⁵⁵', '原文')")
            db.commit()
        rows = search(self.path, "U+25A1 𰻞 U+4E2D U+D800")
        self.assertEqual([r["字組"] for r in rows], ["中", "中", "中", "𰻞", "□"])
        for term in ["ge55", "ɡe⁵⁵", "ge5⁵"]:
            self.assertEqual(search(self.path, term, "pronunciation")[0]["讀音"], "ɡe⁵⁵")

    def test_fts_syntax_is_literal(self):
        self.assertEqual(search(self.path, 'x" OR "zhong1', mode="pronunciation"), [])
        self.assertEqual(len(search(self.path, "zhong1", mode="pronunciation")), 1)
        self.assertEqual(len(search(self.path, "中", offset=2)), 1)

    def test_manifest_hash_and_schema(self):
        out = Path(self.temp.name) / "out"
        manifest = package(self.path, out, "a" * 40, "example/data")
        self.assertEqual(manifest["database"]["sha256"], sha256(out / "mcpdict.db"))
        self.assertEqual(manifest["database"]["size"], self.path.stat().st_size)
        self.assertEqual(json.loads((out / "validation.json").read_text(encoding="utf-8"))["counts"]["langs"], 4)
        with closing(sqlite3.connect(self.path)) as db:
            db.execute("DROP TABLE info")
        with self.assertRaises(ValueError):
            validate(self.path)


if __name__ == "__main__":
    unittest.main()


