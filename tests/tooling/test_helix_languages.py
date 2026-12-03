from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch

from editor.helix.install import install
from editor.helix.languages import install_squid_language

ROOT = Path(__file__).resolve().parents[2]
OPTIONS = {
    "repository": "/projects/squid-lang",
    "executable": "/projects/squid-lang/tools/squid-cli/target/release/squid",
    "definition": (ROOT / "editor/helix/languages.toml").read_text(encoding="utf-8"),
}
LEGACY = '''# >>> squid (managed by /projects/squid) >>>
[language-server.squid]
command = "deno"
args = ["run", "/projects/squid/host/lsp.ts"]

[[language]]
name = "squid"
language-servers = ["squid"]
auto-format = true

[[grammar]]
name = "squid"
source = { path = "/projects/squid/tree-sitter-squid" }
# <<< squid (managed by /projects/squid) <<<
'''


def merge(existing):
    return install_squid_language(existing, **OPTIONS)


class HelixLanguageTests(unittest.TestCase):
    def test_native_server_and_formatter(self):
        installed = merge("")
        executable = OPTIONS["executable"]
        for line in (
            'language-id = "squid"', 'file-types = ["sq"]', 'grammar = "squid"',
            'language-servers = ["squid"]', f'command = "{executable}"', 'args = ["lsp"]',
            'auto-format = true',
            f'formatter = {{ command = "{executable}", args = ["fmt", "--stdin"] }}',
            'path = "/projects/squid-lang/editor/tree-sitter-squid"',
        ):
            self.assertIn(line, installed)
        self.assertEqual(len(re.findall(r"^\[language-server\.squid\]$", installed, re.M)), 1)

    def test_replacement_preserves_neighbors(self):
        before = '# custom settings\n[[language]]\nname = "rust"\n\n'
        after = '\n[[language]]\nname = "bend2"\n'
        installed = merge(before + LEGACY + after)
        self.assertEqual(installed, before + merge("") + after)
        self.assertNotIn("host/lsp.ts", installed)
        self.assertIn("auto-format = true", installed)

    def test_reinstall_is_idempotent(self):
        self.assertEqual(merge(merge(LEGACY)), merge(LEGACY))

    def test_preserves_crlf_when_replacing(self):
        installed = merge(LEGACY.replace("\n", "\r\n"))
        self.assertNotRegex(installed, r"(?<!\r)\n")
        self.assertEqual(merge(installed), installed)

    def test_refuses_incomplete_blocks(self):
        with self.assertRaisesRegex(ValueError, "no closing marker"):
            merge(LEGACY[:LEGACY.index("# <<<")])
        with self.assertRaisesRegex(ValueError, "without its opening marker"):
            merge("# <<< squid (managed by /projects/squid) <<<\n")

    def test_refuses_ambiguous_or_unmanaged_registrations(self):
        for text, error in (
            (LEGACY + LEGACY, "multiple managed"),
            ('[[language]]\nname = "squid"\n', "unmanaged Squid entry"),
            ('[language-server.squid]\ncommand="other"\n', "unmanaged Squid language server"),
        ):
            with self.subTest(error=error), self.assertRaisesRegex(ValueError, error):
                merge(text)

    def test_append_preserves_existing_content_and_separates_blocks(self):
        self.assertEqual(merge("# settings"), "# settings\n\n" + merge(""))
        self.assertEqual(merge("# settings\n"), "# settings\n\n" + merge(""))
        self.assertEqual(merge("# settings\r\n"),
                         "# settings\r\n\r\n" + merge("").replace("\n", "\r\n"))

    def test_paths_must_be_absolute_and_are_escaped(self):
        with self.assertRaisesRegex(ValueError, "absolute"):
            install_squid_language("", **{**OPTIONS, "executable": "squid"})
        text = install_squid_language("", **{**OPTIONS, "executable": '/a space/"quoted"/squid'})
        self.assertIn(r'command = "/a space/\"quoted\"/squid"', text)

    def test_highlight_install_builds_before_touching_config(self):
        with tempfile.TemporaryDirectory() as temp:
            config = Path(temp)
            helix = config / "helix"
            helix.mkdir()
            languages = helix / "languages.toml"
            languages.write_bytes(LEGACY.encode())
            with patch.dict("os.environ", {"XDG_CONFIG_HOME": temp}), \
                 patch("editor.helix.install.subprocess.run") as command:
                command.return_value.returncode = 17
                with self.assertRaisesRegex(RuntimeError, "Tree-sitter build failed.*17"):
                    install(highlight_only=True)
            self.assertEqual(list(helix.iterdir()), [languages])
            self.assertEqual(languages.read_bytes(), LEGACY.encode())
