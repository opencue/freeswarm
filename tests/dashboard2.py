import importlib.util
import json
from html.parser import HTMLParser
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent.parent / "bin" / "fcc_dashboard2.py"
spec = importlib.util.spec_from_file_location("fcc_dashboard2", SCRIPT)
dashboard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dashboard)

EVIL = '"><script>alert(1)</script><img src=https://evil.example/x onerror=alert(2)>&\'</style>'


class Tags(HTMLParser):
    def __init__(self, page):
        super().__init__()
        self.tags, self.attributes = set(), []
        self.feed(page)

    def handle_starttag(self, tag, attrs):
        self.tags.add(tag)
        self.attributes += attrs


def section(page, key):
    return page.split(f'<section id="{key}"')[1].split("</section>")[0]


class TestDashboard(unittest.TestCase):
    def test_malicious_text_stays_text(self):
        report = {key: [{EVIL: EVIL, "status": EVIL}, EVIL] for key, _ in dashboard.SECTIONS}
        report["machine"] = {EVIL: {EVIL: EVIL}}
        report[EVIL] = 1
        page = dashboard.render([(EVIL, report)], title=EVIL)
        parsed = Tags(page)
        self.assertFalse(parsed.tags & {"script", "img", "link", "iframe"})
        self.assertFalse([n for n, _ in parsed.attributes if n == "src" or n.startswith("on")])
        self.assertTrue(all(v.startswith("#") for n, v in parsed.attributes if n == "href"))
        self.assertEqual(page.count("</style>"), 1)
        self.assertIn("&lt;script&gt;", page)

    def test_control_bidi_and_surrogate_characters_are_removed(self):
        page = dashboard.render([("r", {"alerts": ["a\u202eb\x00c\ud800d"]})])
        self.assertIn('data-label="Value"><span>a b c d</span></td>', page)
        page.encode()

    def test_every_feature_has_a_section_and_status_is_in_words(self):
        page = dashboard.render([("one", {"agents": [{"status": "done"}, {"status": "failed"}]}),
                                 ("two", {"agents": [{"status": "pending"}], "costs": {"usd": 3}})])
        for key, _ in dashboard.SECTIONS:
            self.assertIn(f'<section id="{key}"', page)
        heading = section(page, "agents").split("</h2>")[0]
        self.assertIn("Critical", heading)
        self.assertIn("Warning: pending", page)
        self.assertIn("Source: two", page)
        self.assertIn("No data.", section(page, "storage"))
        self.assertNotIn("badge", section(page, "costs"))

    def test_unknown_status_is_not_shown_as_ok(self):
        page = dashboard.render([("r", {"prs": [{"status": "ok"}, {"status": None}]})])
        self.assertIn("Unknown", section(page, "prs").split("</h2>")[0])

    def test_limits_are_announced_and_keep_status(self):
        rows = [{f"c{i}": i for i in range(30)} | {"status": "ok"}]
        rows += [{"status": "ok"}] * dashboard.MAX_ROWS + [{"status": "failed"}]
        page = section(dashboard.render([("r", {"agents": rows})]), "agents")
        self.assertIn("2 more rows not shown.", page)
        self.assertIn("11 more columns not shown.", page)
        self.assertIn('scope="col">status</th>', page)
        self.assertIn("Critical", page.split("</h2>")[0])


class TestCommand(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.folder = Path(temporary.name)

    def run_cli(self, *args):
        return subprocess.run([sys.executable, "-I", str(SCRIPT), *map(str, args)],
                              capture_output=True, env={"LC_ALL": "C"}, timeout=30)

    def report(self, text, name="r.json"):
        path = self.folder / name
        path.write_text(text, encoding="utf-8")
        return path

    def test_help(self):
        result = self.run_cli("--help")
        self.assertEqual(result.returncode, 0)
        self.assertIn(b"REPORT", result.stdout)

    def test_stdout_and_output_file_match(self):
        source = self.report(json.dumps({"alerts": ["Speicher fast voll ✓"]}))
        printed = self.run_cli(source)
        self.assertEqual(printed.returncode, 0, printed.stderr)
        out = self.folder / "page.html"
        self.assertEqual(self.run_cli(source, "-o", out).returncode, 0)
        self.assertEqual(out.read_bytes(), printed.stdout)
        self.assertEqual(sorted(p.name for p in self.folder.iterdir()), ["page.html", "r.json"])

    def test_bad_input_fails_without_output_or_traceback(self):
        out = self.folder / "page.html"
        for text in ("", "nope", "[1]", '{"costs": NaN}', "[" * 100000, " " * (dashboard.MAX_BYTES + 1)):
            result = self.run_cli(self.report(text), "-o", out)
            self.assertEqual(result.returncode, 1, text[:20])
            self.assertNotIn(b"Traceback", result.stderr)
            self.assertFalse(out.exists())
        self.assertEqual(self.run_cli(self.folder / "missing.json").returncode, 1)
        self.assertEqual(self.run_cli().returncode, 2)

    def test_output_never_replaces_a_report(self):
        source = self.report("{}")
        self.assertEqual(self.run_cli(source, "-o", source).returncode, 1)
        self.assertEqual(source.read_text(), "{}")


if __name__ == "__main__":
    unittest.main()
