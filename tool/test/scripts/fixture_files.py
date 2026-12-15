#!/usr/bin/env python3
"""Generated E2E test files.

  fixture_files.py tinted <out.pdf>
  fixture_files.py outline <out.pdf>
  fixture_files.py large-library <demo-library.zip> <out.zip> <count>
"""
import json
import sys
import uuid
import zipfile

PAGE_W, PAGE_H = 595, 842


def pdf(pages, outline=()):
    """pages: content streams (bytes), one A4 page each, Helvetica as /F1.

    outline: (title, page index or None, children) entries.
    """
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        None,
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    kids = []
    for content in pages:
        objects.append(b"<< /Length %d >>\nstream\n" % len(content) + content + b"\nendstream")
        objects.append(
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] "
            b"/Resources << /Font << /F1 3 0 R >> >> /Contents %d 0 R >>"
            % (PAGE_W, PAGE_H, len(objects))
        )
        kids.append(b"%d 0 R" % len(objects))
    objects[1] = b"<< /Type /Pages /Kids [%s] /Count %d >>" % (b" ".join(kids), len(kids))
    if outline:
        objects.append(None)
        root = len(objects)
        first, last = outline_items(objects, kids, outline, root)
        objects[root - 1] = b"<< /Type /Outlines /First %d 0 R /Last %d 0 R /Count %d >>" % (
            first, last, len(outline))
        objects[0] = b"<< /Type /Catalog /Pages 2 0 R /Outlines %d 0 R /PageMode /UseOutlines >>" % root

    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for i, body in enumerate(objects, 1):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % i + body + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1)
    for offset in offsets:
        out += b"%010d 00000 n \n" % offset
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objects) + 1, xref)
    return bytes(out)


def pdf_string(s):
    if s.isascii():
        return b"(" + s.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)").encode() + b")"
    return b"<FEFF" + s.encode("utf-16-be").hex().upper().encode() + b">"


def outline_items(objects, kids, items, parent):
    numbers = []
    for _ in items:
        objects.append(None)
        numbers.append(len(objects))
    for i, (title, page, children) in enumerate(items):
        d = b"<< /Title %s /Parent %d 0 R" % (pdf_string(title), parent)
        if i > 0:
            d += b" /Prev %d 0 R" % numbers[i - 1]
        if i < len(items) - 1:
            d += b" /Next %d 0 R" % numbers[i + 1]
        if children:
            first, last = outline_items(objects, kids, children, numbers[i])
            d += b" /First %d 0 R /Last %d 0 R /Count %d" % (first, last, len(children))
        if page is not None:
            d += b" /Dest [%s /XYZ null null null]" % kids[page]
        objects[numbers[i] - 1] = d + b" >>"
    return numbers[0], numbers[-1]


def text(x, y, size, s):
    return b"BT /F1 %d Tf %d %d Td (%s) Tj ET\n" % (size, x, y, s.encode("ascii"))


def tinted_page(number):
    # Cream paper, content inside 20% margins on every side.
    left, right, top, bottom = 119, 476, 674, 168
    c = bytearray(b"0.96 0.92 0.80 rg 0 0 %d %d re f\n0 0 0 rg 0 0 0 RG 0.8 w\n" % (PAGE_W, PAGE_H))
    c += text(left, top - 18, 18, "Tinted margins, page %d" % number)
    staff_top = top - 50
    while staff_top - 32 >= bottom:
        for line in range(5):
            y = staff_top - line * 8
            c += b"%d %d m %d %d l S\n" % (left, y, right, y)
        for x in (left, (left + right) // 2, right):
            c += b"%d %d m %d %d l S\n" % (x, staff_top, x, staff_top - 32)
        for k in range(8):
            x = left + 20 + k * 40
            y = staff_top - 4 - ((k * 3 + number) % 7) * 4
            c += b"%d %d 9 7 re f\n" % (x, y - 3)
        staff_top -= 76
    c += text(left, bottom, 10, "Sheetopia E2E fixture")
    return bytes(c)


def tinted(out):
    with open(out, "wb") as f:
        f.write(pdf([tinted_page(1), tinted_page(2)]))


LONG_TITLE = "Variations on a theme that is far too long to fit below a thumbnail"


def outlined(out):
    # Five pages. Appendix has no destination, so its child moves up a level.
    headings = ["Suite in G, Prelude", "Staendchen", "Gigue", "Variations", "Encore, Lullaby"]
    outline = [
        ("Suite in G", 0, [("Prelude", 0, []), ("St\u00e4ndchen", 1, []), ("Gigue", 2, [])]),
        (LONG_TITLE, 3, []),
        ("Encore", 4, []),
        ("Appendix", None, [("Lullaby", 4, [])]),
    ]
    contents = [
        text(72, 760, 24, "Page %d: %s" % (i + 1, heading)) + text(72, 72, 10, "Sheetopia E2E fixture")
        for i, heading in enumerate(headings)
    ]
    with open(out, "wb") as f:
        f.write(pdf(contents, outline))


def large_library(demo, out, count):
    namespace = uuid.UUID("5d0f6c5e-3a54-4f3e-9a8e-2b8c6f1e0a01")
    with zipfile.ZipFile(demo) as src, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as dst:
        scores = json.loads(src.read("scores.json"))
        for info in src.infolist():
            if info.filename != "scores.json":
                dst.writestr(info, src.read(info))
        for i in range(1, count + 1):
            sid = str(uuid.uuid5(namespace, "bulk-%d" % i))
            title = "Bulk score %03d" % i
            scores.append({
                "id": sid,
                "title": title,
                "fileType": "pdf",
                "fileUpdatedAt": "2026-01-01T12:00:00.000Z",
                "metadataUpdatedAt": "2026-01-01T12:00:00.000Z",
                "tagIds": [],
                "type": "score",
                "metadata": {
                    "composer": "", "arranger": "", "partOf": "", "musicalKey": "",
                    "source": "", "sourceLink": "", "notes": "", "difficulty": 0,
                    "instruments": [], "genres": [], "annotations": {},
                },
            })
            dst.writestr("scores/%s/score.pdf" % sid, pdf([text(100, 700, 24, title)]))
        dst.writestr("scores.json", json.dumps(scores, indent=2))


if __name__ == "__main__":
    match sys.argv[1:]:
        case ["tinted", out]:
            tinted(out)
        case ["outline", out]:
            outlined(out)
        case ["large-library", demo, out, count]:
            large_library(demo, out, int(count))
        case _:
            sys.exit(__doc__)
