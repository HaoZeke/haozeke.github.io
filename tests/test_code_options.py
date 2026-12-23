"""The options of code blocks in posts that Pandoc converts. Needs pandoc."""

import subprocess
import unittest
from pathlib import Path
from textwrap import dedent, indent

FILTER = Path(__file__).resolve().parents[1] / "setup" / "code-options.lua"
# What ox-hugo asks for, as far as it matters for code.
TARGET = "markdown-raw_attribute-fenced_code_attributes"


def converted(markdown):
    command = ["pandoc", "-f", "markdown", "-t", TARGET, f"--lua-filter={FILTER}"]
    return subprocess.run(command, input=markdown, capture_output=True, check=True, text=True).stdout


class CodeOptions(unittest.TestCase):
    def test_options_stay_behind_the_language(self):
        block = '```f90 { title="main.f90" run="false" }\nend program\n```\n'
        self.assertEqual(converted(block), block)

    def test_a_block_without_a_language_keeps_its_title(self):
        block = '``` { title="LICENSE" }\nMIT\n```\n'
        self.assertEqual(converted(block), block)

    def test_other_blocks_are_as_pandoc_writes_them(self):
        self.assertEqual(converted("```bash\nls\n```\n"), "``` bash\nls\n```\n")

    def test_a_fence_is_longer_than_those_in_the_code(self):
        block = '````md { title="a.md" }\n```\ncode\n```\n````\n'
        self.assertEqual(converted(block), block)

    def test_a_block_stays_in_its_list(self):
        block = '```bash { title="a.sh" }\nls\n\npwd\n```\n'
        items = converted(f"- first\n\n{indent(block, '  ')}\n- second\n")
        # How far Pandoc indents what belongs to an item depends on its version.
        inside = items.split("first\n\n")[1].split("\n-")[0]
        self.assertTrue(inside.startswith("  "))
        self.assertEqual(dedent(inside), block)


if __name__ == "__main__":
    unittest.main()
