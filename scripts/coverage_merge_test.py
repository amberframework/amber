"""Exercises line union and the file contract independently of the compiler."""

import contextlib
import io
import itertools
import json
import tempfile
import unittest
from pathlib import Path

from coverage_merge import load_part, main, merge


class CoverageMergeTest(unittest.TestCase):
    def test_a_hit_in_any_part_counts_once(self):
        # A line is absent, measured or hit. Ask every prefix of the five jobs.
        for states in itertools.product((None, False, True), repeat=5):
            reports = []
            for i, state in enumerate(states):
                reports.append({} if state is None else {("a", 1): state})
                seen = set(states[:i + 1])
                expected = [] if seen == {None} else [
                    {"file": "a", "total_lines": 1, "covered_lines": int(True in seen)}]
                self.assertEqual(expected, merge(reports)["files"], "a hit in any part counts once")

    def test_file_and_line_both_matter(self):
        self.assertEqual(merge([{("a", 1): True, ("b", 1): False}, {("a", 2): False}]),
                         {"files": [{"file": "a", "total_lines": 2, "covered_lines": 1},
                                    {"file": "b", "total_lines": 1, "covered_lines": 0}]})

    def test_part_edges(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / "part-1" / "cobertura.xml"
            path.parent.mkdir()
            xml = (f'<coverage lines-valid="1" lines-covered="1"><sources><source>{root}/src/</source>'
                   '</sources><class filename="x.cr"><lines><line number="1" hits="1"/>'
                   '</lines></class></coverage>')
            line = '<line number="1" hits="1"/>'
            miss = xml.replace('hits="1"', 'hits="0"').replace('lines-covered="1"', 'lines-covered="0"')
            duplicate = xml.replace(line, line + line)
            with self.assertRaisesRegex(SystemExit, "^coverage: missing part 2$"):
                load_part(root, 2, root)

            # Keep other fields valid so a second guard cannot hide a regression.
            invalid = {
                "empty": "",
                "truncated": xml[:-1],
                "missing source": "<coverage/>",
                "wrong root": xml.replace("coverage", "report"),
                "parent": xml.replace("x.cr", "../x.cr"),
                "sibling source": xml.replace("/src/", "/src-other/"),
                "absolute sibling": xml.replace("x.cr", str(root / "lib/x.cr")),
                "duplicate": duplicate,
                "duplicate with raw counts": duplicate.replace('lines-valid="1" lines-covered="1"',
                                                               'lines-valid="2" lines-covered="2"'),
                "zero line": xml.replace('number="1"', 'number="0"'),
                "negative hits": miss.replace('hits="0"', 'hits="-1"'),
                "missing hits": xml.replace(' hits="1"', ""),
                "invalid number": xml.replace('number="1"', 'number="x"'),
                "wrong total": xml.replace('lines-valid="1"', 'lines-valid="2"'),
                "wrong hits": xml.replace('hits="1"', 'hits="0"'),
                "no measured lines": xml.replace(line, "").replace('lines-valid="1" lines-covered="1"',
                                                                   'lines-valid="0" lines-covered="0"'),
            }
            for case, data in invalid.items():
                with self.subTest(case=case):
                    path.write_text(data)
                    with self.assertRaisesRegex(SystemExit, "^coverage: invalid part 1$"):
                        load_part(root, 1, root)

            path.write_text(miss)
            self.assertEqual({("src/x.cr", 1): False}, load_part(root, 1, root))
            path.write_text(xml)
            self.assertEqual({("src/x.cr", 1): True}, load_part(root, 1, root))
            path.write_text(xml.replace('hits="1"', 'hits="2"'))
            self.assertEqual({("src/x.cr", 1): True}, load_part(root, 1, root))

    def test_matrix_size_and_missing_report(self):
        for args in [[], ["."], [".", "1", "extra"], [".", "0"], [".", "01"], [".", "257"], [".", "x"]]:
            with self.subTest(args=args):
                with self.assertRaisesRegex(SystemExit, "^usage: coverage_merge.py DIRECTORY PART_COUNT_1_TO_256$"):
                    main(args)
        with tempfile.TemporaryDirectory() as folder:
            data = (f'<coverage lines-valid="1" lines-covered="1"><sources><source>{Path.cwd()}/src/</source>'
                    '</sources><class filename="x.cr"><lines><line number="1" hits="1"/>'
                    '</lines></class></coverage>')
            for n in range(1, 257):
                directory = Path(folder) / f"part-{n}"
                directory.mkdir()
                (directory / "cobertura.xml").write_text(data)
                if n == 1:
                    with self.assertRaisesRegex(SystemExit, "^coverage: missing part 2$"):
                        main([folder, "2"])
            for count in ["1", "256"]:
                with contextlib.redirect_stdout(io.StringIO()) as output:
                    main([folder, count])
                self.assertEqual([{"file": "src/x.cr", "total_lines": 1, "covered_lines": 1}],
                                 json.loads(output.getvalue())["files"])


if __name__ == "__main__":
    unittest.main()
