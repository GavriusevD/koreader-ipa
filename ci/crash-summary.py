#!/usr/bin/env python3
"""Короткая выжимка из отчёта о падении (.ips): причина и стек упавшего потока."""
import json
import sys

text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
head, _, body = text.partition("\n")
try:
    d = json.loads(body)
except ValueError:
    print(text[:3000])
    sys.exit()
images = d.get("usedImages", [])


def show(frames):
    for f in frames[:28]:
        i = f.get("imageIndex", -1)
        image = images[i].get("name", "?") if 0 <= i < len(images) else "?"
        print(f"    {image:32} {f.get('symbol', hex(f.get('imageOffset', 0)))} + {f.get('symbolLocation', 0)}")


print("time:       ", d.get("procLaunch"), "->", d.get("captureTime"))
print("exception:  ", json.dumps(d.get("exception")))
print("termination:", json.dumps(d.get("termination")))
print("asi:        ", json.dumps(d.get("asi"))[:1500])
if d.get("lastExceptionBacktrace"):
    print("  last exception:")
    show(d["lastExceptionBacktrace"])
for n, t in enumerate(d.get("threads", [])):
    if t.get("triggered"):
        print(f"  thread {n} {t.get('name', '')} {t.get('queue', '')}")
        show(t.get("frames", []))
