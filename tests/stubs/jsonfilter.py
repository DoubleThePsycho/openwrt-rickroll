#!/usr/bin/env python3
"""Stand-in for the few jsonfilter expressions the scripts use. TEST USE ONLY.

jsonfilter (-i FILE | -s JSON) -e EXPR, where EXPR is @ followed by .key,
['key'], .* or [@.key="value"] steps. Prints the match; exits 1 if there is none.
"""
import json
import re
import sys

opts = dict(zip(sys.argv[1::2], sys.argv[2::2]))
try:
    if "-i" in opts:
        with open(opts["-i"], encoding="utf-8") as fh:
            nodes = [json.load(fh)]
    else:
        nodes = [json.loads(opts["-s"])]
except (OSError, KeyError, ValueError):
    sys.exit(1)

step = re.compile(r"""\.(\w+|\*)|\['([^']*)'\]|\[@\.(\w+)="([^"]*)"\]""")
expr = opts["-e"][1:]
pos = 0
while pos < len(expr):
    m = step.match(expr, pos)
    if not m:
        sys.exit("jsonfilter stub: unsupported expression " + opts["-e"])
    pos = m.end()
    key = m.group(1) or m.group(2)
    if key == "*":
        nodes = [v for n in nodes if isinstance(n, dict) for v in n.values()]
    elif key is not None:
        nodes = [n[key] for n in nodes if isinstance(n, dict) and key in n]
    else:
        nodes = [i for n in nodes if isinstance(n, list) for i in n
                 if isinstance(i, dict) and i.get(m.group(3)) == m.group(4)]

if not nodes:
    sys.exit(1)
sys.stdout.reconfigure(newline="\n")
for n in nodes:
    print(n if isinstance(n, str) else json.dumps(n))
