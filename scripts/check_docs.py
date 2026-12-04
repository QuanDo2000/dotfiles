#!/usr/bin/env python3
"""Check local Markdown file targets and the README installer contract."""
import re
import sys
from pathlib import Path
from urllib.parse import unquote, urlsplit

DESTINATION = r'\s*(?:<([^<>\n]+)>|([^\s()]+))'
INLINE_LINK = re.compile(r'\]\(' + DESTINATION + r'(?:\s+["\'][^"\'\n]*["\'])?\s*\)')
REFERENCE = re.compile(r'^ {0,3}\[[^\]]+\]:' + DESTINATION)
FENCE = re.compile(r'^ {0,3}(`{3,}|~{3,})(.*)$')
INLINE_CODE = re.compile(r'(`+)[^`]*?\1')
UNSAFE_INSTALL = (
    'sudo bash ./dotfile packages',
    'sudo bash ./dotfile all',
    'bash ./dotfile packages` then `bash ./dotfile all',
    'Then `bash ./dotfile all`',
)


def links(text):
    fence = ''
    for number, line in enumerate(text.splitlines(), 1):
        marker = FENCE.match(line)
        if fence:
            if marker and marker[1].startswith(fence) and not marker[2].strip():
                fence = ''
            continue
        if marker:
            fence = marker[1]
            continue
        line = INLINE_CODE.sub('', line)
        matches = list(INLINE_LINK.finditer(line))
        reference = REFERENCE.match(line)
        if reference:
            matches.append(reference)
        for match in matches:
            yield number, match[1] or match[2]


def check(root):
    readme = root / 'README.md'
    errors = []
    for file in (readme, *sorted((root / 'docs').rglob('*.md'))):
        name = file.relative_to(root)
        try:
            if file.is_symlink():
                raise ValueError('expected a regular Markdown file')
            text = file.read_text(encoding='utf-8')
        except (OSError, ValueError) as error:
            errors.append(f'{name}: {error}')
            continue
        if file == readme:
            for command in UNSAFE_INSTALL:
                if command in text:
                    errors.append(f'{name}: unsafe installer instruction: {command}')
        for number, destination in links(text):
            try:
                url = urlsplit(destination)
                if url.scheme or url.netloc or not url.path:
                    continue  # Do not fetch external links or check rendered anchors.
                path = unquote(url.path)
                target = (root / path.lstrip('/') if path.startswith('/') else file.parent / path).resolve()
                if target.is_relative_to(root) and target.exists():
                    continue
            except (OSError, RuntimeError, ValueError):
                pass
            errors.append(f'{name}:{number}: invalid local link: {destination}')
    return errors


if __name__ == '__main__':
    directory = Path(__file__).resolve().parents[1] if len(sys.argv) == 1 else Path(sys.argv[1]).resolve()
    errors = check(directory)
    for error in errors:
        print(error, file=sys.stderr)
    raise SystemExit(bool(errors))
