"""
Lint of the SQL templates against the skill's own rule (SKILL.md: no * in silver and gold inserts, an
explicit column list on both sides), so lineage tools can follow every column back to its source.

    python -m unittest discover -s tests -v
"""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FILES = [ROOT / 'SKILL.md', *sorted((ROOT / 'references').glob('*.md'))]
INSERT = re.compile(r'\binsert\s+into\s+((?:silver|gold)\.\w+)\s*(\(?)', re.I)
STAR = re.compile(r'(?:\bselect\s+(?:distinct\s+)?|,\s*)(?:\w+\.)?\*(?=\s*(?:,|from\b|$))', re.I | re.M)


def sql_blocks(text):
    """(first line number, sql without line comments) of every ```sql block."""
    for m in re.finditer(r'^```sql\n(.*?)^```', text, re.S | re.M):
        line = text.count('\n', 0, m.start(1)) + 1
        yield line, re.sub(r'--[^\n]*', '', m.group(1))


def findings(text):
    out = []
    for first, sql in sql_blocks(text):
        for m in INSERT.finditer(sql):
            where = f'line {first + sql.count(chr(10), 0, m.start())}: {m.group(1)}'
            end = sql.find(';', m.end())
            body = sql[m.end():end if end >= 0 else len(sql)]
            if not m.group(2) or re.match(r'\s*select\b', body, re.I):
                out.append(f'{where} – no column list')
            if STAR.search(body):
                out.append(f'{where} – * in the select')
    return out


class LintTests(unittest.TestCase):
    def test_lint_finds_the_errors(self):
        def lint(sql):
            return findings(f'```sql\n{sql}\n```\n')
        self.assertEqual(len(lint('insert into gold.a select x from t;')), 1)
        self.assertEqual(len(lint('insert into gold.a (x) select x from (select *, 1 as n from t) s;')), 1)
        self.assertEqual(len(lint('insert into gold.a (x) select s.x from (select s.*, 1 as n from t s) s;')), 1)
        self.assertEqual(lint('insert into gold.a (x) select count(*) from t;'), [])
        self.assertEqual(lint('insert into gold.a (x) select a * b as x from t;'), [])
        self.assertEqual(lint('insert into bronze.raw_lines select * from s;'), [])

    def test_templates(self):
        bad = [f'{f.name} {x}' for f in FILES for x in findings(f.read_text(encoding='utf-8'))]
        self.assertEqual(bad, [])


if __name__ == '__main__':
    unittest.main()
