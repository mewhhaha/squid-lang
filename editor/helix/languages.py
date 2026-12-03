"""Merge Squid's managed registration into Helix languages.toml."""

import json
import os
import re


def install_squid_language(existing, *, repository, executable, definition):
    if not os.path.isabs(repository) or not os.path.isabs(executable):
        raise ValueError("Helix requires absolute repository and executable paths.")
    openings = list(re.finditer(r"^# >>> squid \(managed by (.+)\) >>>\r?$",
                                existing, re.MULTILINE))
    if len(openings) > 1:
        raise ValueError("languages.toml contains multiple managed Squid blocks.")

    start = end = len(existing)
    if openings:
        opening = openings[0]
        start = opening.start()
        closing = f"# <<< squid (managed by {opening[1]}) <<<"
        closing_start = existing.find(closing, opening.end())
        if closing_start < 0:
            raise ValueError("languages.toml has a managed Squid block with no closing marker.")
        end = closing_start + len(closing)

    outside = existing[:start] + existing[end:]
    if re.search(r"""^\s*name\s*=\s*["']squid["']\s*(?:#.*)?$""", outside, re.MULTILINE):
        raise ValueError("languages.toml has an unmanaged Squid entry; move it into the managed block before installing.")
    if re.search(r"^\s*\[language-server\.squid\]\s*(?:#.*)?$", outside, re.MULTILINE):
        raise ValueError("languages.toml has an unmanaged Squid language server.")
    if re.search(r"^# <<< squid \(managed by .+\) <<<\r?$", outside, re.MULTILINE):
        raise ValueError("languages.toml has a Squid closing marker without its opening marker.")

    executable_json = json.dumps(os.fspath(executable), ensure_ascii=False)
    definition = re.sub(r'^command = "squid"$', lambda _: f"command = {executable_json}",
                        definition.rstrip(), count=1, flags=re.MULTILINE)
    definition = re.sub(r'^formatter = \{ command = "squid",',
                        lambda _: f"formatter = {{ command = {executable_json},",
                        definition, count=1, flags=re.MULTILINE)
    grammar = json.dumps(os.path.join(repository, "editor", "tree-sitter-squid"), ensure_ascii=False)
    newline = "\r\n" if "\r\n" in existing else "\n"
    block = "\n".join([
        f"# >>> squid (managed by {repository}) >>>",
        definition,
        "",
        "[[grammar]]",
        'name = "squid"',
        f"source = {{ path = {grammar} }}",
        f"# <<< squid (managed by {repository}) <<<",
    ])
    block = re.sub(r"\r?\n", newline, block)
    if openings:
        return existing[:start] + block + existing[end:]
    separator = newline * (1 if existing.endswith("\n") else 2) if existing else ""
    return existing + separator + block + newline
