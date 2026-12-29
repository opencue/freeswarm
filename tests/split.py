"""Offline planner preflight: an invalid batch must emit no tasks."""
import subprocess
import sys
from pathlib import Path

helper = Path(__file__).resolve().parents[1] / "bin/fcc-split"


def run(text):
    return subprocess.run([sys.executable, helper], input=text, capture_output=True, text=True)


plain = "# comment\nfree | a | . | read | @split.md\nauto | b | . | write | inspect A | B\n"
prefix = "simple | audit | ./a b | read | @split "
row = prefix + '["Find A | B", "List tests"]'
result = run(plain + row)
assert result.returncode == 0 and result.stdout == plain + (
    "simple | audit-1 | ./a b | read | Find A | B\nsimple | audit-2 | ./a b | read | List tests"
)
collision = "free | audit-2 | . | read | Inspect"
numbered = subprocess.check_output([sys.executable, helper, "--numbered"], input=row + "\n# next", text=True)
assert [line.split("\t")[0] for line in numbered.splitlines()] == ["1", "1", "2"]
for invalid in (
    row.replace("read", "write"), row.replace("simple", "free"), row.replace("simple", "codex"),
    row.replace("audit", "a" * 48), row + "\n" + collision, collision + "\n" + row,
    prefix + "not-json", prefix + '["a"]', prefix + '["a", 1]', prefix + '["a", " a "]',
    prefix + '["a", "@file"]', prefix + '["a", ""]', prefix + r'["a", "b\nquality | c | . | write | x"]',
    prefix + r'["a", "b\u0000c"]', prefix + str(list(range(17))),
):
    result = run(plain + invalid)
    assert result.returncode != 0 and not result.stdout, invalid
