#!/usr/bin/env python3
"""Пять страниц с книжными пропорциями (1:1.45), чтобы видеть режим просмотра."""
import sys

W, H, N = 400, 580, 5
objs = ["<< /Type /Catalog /Pages 2 0 R >>",
        f"<< /Type /Pages /Count {N} /Kids [{' '.join(f'{4 + 2 * i} 0 R' for i in range(N))}] >>",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
for i in range(N):
    text = f"BT /F1 40 Tf 60 500 Td (Page {i + 1}) Tj ET\n" + "".join(
        f"BT /F1 14 Tf 40 {470 - 20 * k} Td (Line {k + 1} of the text on page {i + 1} of the sample) Tj ET\n" for k in range(22))
    objs.append(f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {W} {H}] /Contents {5 + 2 * i} 0 R /Resources << /Font << /F1 3 0 R >> >> >>")
    objs.append(f"<< /Length {len(text)} >>\nstream\n{text}endstream")
out, offsets = b"%PDF-1.4\n", []
for n, o in enumerate(objs, 1):
    offsets.append(len(out))
    out += f"{n} 0 obj\n{o}\nendobj\n".encode()
start = len(out)
out += f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode() + b"".join(f"{o:010d} 00000 n \n".encode() for o in offsets)
out += f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n".encode()
open(sys.argv[1], "wb").write(out)
