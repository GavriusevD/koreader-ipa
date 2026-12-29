#!/usr/bin/env python3
"""Книга из шести глав для проверки Page browser."""
import sys, zipfile
chapters = range(1, 7)
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("mimetype", "application/epub+zip", zipfile.ZIP_STORED)
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    z.writestr("c.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="i"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Long book</dc:title><dc:language>en</dc:language><dc:identifier id="i">long-book</dc:identifier></metadata><manifest><item id="n" href="n.ncx" media-type="application/x-dtbncx+xml"/>' + "".join(f'<item id="c{c}" href="c{c}.xhtml" media-type="application/xhtml+xml"/>' for c in chapters) + '</manifest><spine toc="n">' + "".join(f'<itemref idref="c{c}"/>' for c in chapters) + "</spine></package>")
    z.writestr("n.ncx", '<?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><navMap>' + "".join(f'<navPoint id="p{c}" playOrder="{c}"><navLabel><text>Chapter {c}</text></navLabel><content src="c{c}.xhtml"/></navPoint>' for c in chapters) + "</navMap></ncx>")
    for c in chapters:
        z.writestr(f"c{c}.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{c}</title></head><body><h1>Chapter {c}</h1>' + "".join(f"<p>Chapter {c}, paragraph {n}. " + "The quick brown fox jumps over the lazy dog. " * 6 + "</p>" for n in range(1, 41)) + "</body></html>")
