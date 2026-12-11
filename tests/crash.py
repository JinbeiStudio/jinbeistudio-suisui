# SPDX-License-Identifier: GPL-2.0-or-later
"""Prints a macOS crash report's cause and the crashing thread's frames (CI shows it when a test crashes)."""
import json
import sys

text = open(sys.argv[1]).read()
body = json.loads(text[text.index('\n') + 1:])
print('exception:', body.get('exception'), body.get('termination', {}).get('indicator', ''))
print('asi:', body.get('asi', ''))
images = body.get('usedImages', [])
thread = next((t for t in body.get('threads', []) if t.get('triggered')), {})
for f in thread.get('frames', [])[:25]:
    img = images[f['imageIndex']] if f.get('imageIndex', -1) < len(images) else {}
    print(f"  {img.get('name', '?'):32} {f.get('symbol', hex(f.get('imageOffset', 0)))}")
