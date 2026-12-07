#!/usr/bin/env python3
"""Compare private before/after native session snapshots without printing URLs."""
import argparse
import json
from pathlib import Path


def check_recovery(before, after):
    old, new = before['tabs'], after['tabs']
    fields = ('id', 'url', 'pinned', 'active')
    if len(old) != len(new):
        raise ValueError(f'Tab count changed: {len(old)} -> {len(new)}')
    for index, (expected, actual) in enumerate(zip(old, new)):
        for field in fields:
            if expected[field] != actual[field]:
                raise ValueError(f'Tab {index}: {field} changed')
    if len({tab['id'] for tab in new}) != len(new):
        raise ValueError('Duplicate native tab IDs')
    if sum(bool(tab['active']) for tab in new) != 1:
        raise ValueError('Expected exactly one selected tab')
    return len(new)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('before', type=Path)
    parser.add_argument('after', type=Path)
    args = parser.parse_args()
    try:
        count = check_recovery(json.loads(args.before.read_text()), json.loads(args.after.read_text()))
    except (ValueError, KeyError, TypeError) as error:
        raise SystemExit(str(error))
    print(f'PASS: {count} tabs retain IDs, order, URLs, pinning and selection')
