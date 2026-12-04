#!/usr/bin/env python3
"""Deterministic iOS versions shared by public and bundled builds."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from release import tag_metadata


def metadata(tag, commit, timestamp, bundled=False):
    if not re.fullmatch(r'[0-9a-f]{40}', commit):
        raise ValueError('Invalid source commit')
    created = datetime.fromtimestamp(int(timestamp), timezone.utc)
    days = (created.date() - datetime(2020, 1, 1).date()).days + 1
    if not 1 <= days <= 9999:
        raise ValueError('Source timestamp is outside the supported iOS build-number epoch')
    if tag:
        display = tag_metadata(tag)['version']
        marketing = re.match(r'\d+\.\d+\.\d+', display)[0]
    else:
        marketing = '0.0.0'
        display = '0.0.0-' + ('bundled' if bundled else 'dev') + '+' + commit[:7]
    return dict(marketing_version=marketing, build_version=f'{days}.{created.hour}.{created.minute}',
                display_version=display, commit=commit, tag=tag)


def source_metadata(public, tag='', bundled=False, expected_commit=''):
    def git(*args):
        return subprocess.check_output(['git', '-C', str(public), *args], text=True).strip()
    commit = git('rev-parse', 'HEAD')
    if expected_commit and commit != expected_commit:
        raise ValueError('Source checkout differs from the release coordinator commit')
    if tag:
        tag_metadata(tag)
        if git('rev-parse', '--verify', f'refs/tags/{tag}^{{commit}}') != commit:
            raise ValueError('Source checkout differs from the release tag')
    return metadata(tag, commit, git('show', '-s', '--format=%ct', 'HEAD'), bundled)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--public', type=Path, default=Path.cwd())
    parser.add_argument('--tag', default='')
    parser.add_argument('--expected-commit', default='')
    parser.add_argument('--bundled', action='store_true')
    parser.add_argument('--github-output', type=Path)
    args = parser.parse_args()
    result = source_metadata(args.public, args.tag, args.bundled, args.expected_commit)
    if args.github_output:
        with args.github_output.open('a', encoding='utf-8') as output:
            for key, value in result.items():
                output.write(f'{key}={value}\n')
    print(json.dumps(result))


if __name__ == '__main__':
    main()
