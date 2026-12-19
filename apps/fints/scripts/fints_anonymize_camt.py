#!/usr/bin/env python3
"""Length-preserving anonymizer for a raw camt.052/053 XML dump.

Usage:

    python3 scripts/fints_anonymize_camt.py input.xml output.xml

Only text nodes are replaced; tags and attributes stay intact, so the result
is still well-formed XML. The file is not meant to be committed with real
account data unless this step has been reviewed.
"""

import sys

import fints_anonymize_logs as logs


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__.strip(), file=sys.stderr)
        return 2

    source, target = sys.argv[1], sys.argv[2]

    with open(source, "rb") as handle:
        data = handle.read()

    anonymized = logs.redact_xml(data)

    with open(target, "wb") as handle:
        handle.write(anonymized)

    print(f"wrote {target} ({len(data)} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
