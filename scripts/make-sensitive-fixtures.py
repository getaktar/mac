#!/usr/bin/env python3
"""Writes the PDF and ZIP fixtures of docs/sensitive-files-vectors.json
into docs/fixtures/ (docs/checks-and-extras.md, part 1).

Run from anywhere: python3 scripts/make-sensitive-fixtures.py
The output is byte for byte the same on every run (fixed dates, no
compression in the PDFs, a fixed ZIP timestamp), so the fixtures in git
only change when this script does.

The secrets are made up and split here, so secret scanners reading this
script don't flag it; in the fixtures they are whole.
"""

import io
import os
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "docs", "fixtures")

# A made-up "sk-" key (the api-key kind of docs/sensitive-info-vectors.json).
KEY_A = "sk-" + "aktarFixtureOnly" + "0000000000000001"
KEY_B = "sk-" + "aktarFixtureOnly" + "0000000000000002"
EMAIL = "jane.doe" + "@" + "example.com"
PRIVATE_KEY = (
    "-----BEGIN OPENSSH " + "PRIVATE KEY-----\n"
    "b3BlbnNzaC1rZXktdjEAAAAAfixtureonlynotarealkey\n"
    "-----END OPENSSH " + "PRIVATE KEY-----\n"
)
ZIP_DATE = (2026, 12, 10, 12, 0, 0)


# MARK: - PDF

def pdf_string(text):
    return "(" + text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)") + ")"


def make_pdf(pages, info=None, xmp_creator=None):
    """pages: a list of pages, each a list of lines (Helvetica 12)."""
    objects = []  # bodies; object n is objects[n - 1]

    def add(body):
        objects.append(body)
        return len(objects)

    catalog = add(None)
    pages_id = add(None)
    font = add(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    page_ids = []
    for lines in pages:
        ops = ["BT", "/F1 12 Tf", "14 TL", "72 720 Td"]
        for line in lines:
            ops.append(pdf_string(line) + " Tj T*")
        ops.append("ET")
        stream = ("\n".join(ops) + "\n").encode("latin-1")
        content = add(b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"endstream")
        page_ids.append(add(None))
        objects[page_ids[-1] - 1] = (
            "<< /Type /Page /Parent %d 0 R /MediaBox [0 0 612 792] "
            "/Resources << /Font << /F1 %d 0 R >> >> /Contents %d 0 R >>" % (pages_id, font, content)
        ).encode("latin-1")
    objects[pages_id - 1] = (
        "<< /Type /Pages /Kids [%s] /Count %d >>" % (" ".join("%d 0 R" % p for p in page_ids), len(page_ids))
    ).encode("latin-1")
    metadata = ""
    if xmp_creator is not None:
        xmp = (
            '<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>\n'
            '<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
            '<rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">'
            "<dc:creator><rdf:Seq><rdf:li>%s</rdf:li></rdf:Seq></dc:creator>"
            "</rdf:Description></rdf:RDF></x:xmpmeta>\n"
            '<?xpacket end="w"?>' % xmp_creator
        ).encode("utf-8")
        meta = add(b"<< /Type /Metadata /Subtype /XML /Length %d >>\nstream\n" % len(xmp) + xmp + b"\nendstream")
        metadata = " /Metadata %d 0 R" % meta
    objects[catalog - 1] = ("<< /Type /Catalog /Pages %d 0 R%s >>" % (pages_id, metadata)).encode("latin-1")
    info_ref = ""
    if info:
        body = "<< " + " ".join("/%s %s" % (k, pdf_string(v)) for k, v in info.items()) + " >>"
        info_ref = " /Info %d 0 R" % add(body.encode("latin-1"))

    out = io.BytesIO()
    out.write(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for number, body in enumerate(objects, start=1):
        offsets.append(out.tell())
        out.write(b"%d 0 obj\n" % number + body + b"\nendobj\n")
    xref = out.tell()
    out.write(b"xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1))
    for offset in offsets:
        out.write(b"%010d 00000 n \n" % offset)
    out.write(("trailer\n<< /Size %d /Root %d 0 R%s >>\n" % (len(objects) + 1, catalog, info_ref)).encode("latin-1"))
    out.write(b"startxref\n%d\n%%%%EOF\n" % xref)
    return out.getvalue()


# MARK: - ZIP

def make_zip(entries):
    """entries: (name, bytes) pairs, deflated, with a fixed date."""
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in entries:
            info = zipfile.ZipInfo(name, date_time=ZIP_DATE)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            archive.writestr(info, data)
    return out.getvalue()


def write(name, data):
    with open(os.path.join(OUT, name), "wb") as f:
        f.write(data)
    print("%-28s %6d bytes" % (name, len(data)))


def main():
    os.makedirs(OUT, exist_ok=True)
    producer = {"Creator": "Aktar fixtures", "Producer": "make-sensitive-fixtures.py"}

    write("pdf-clean.pdf", make_pdf(
        [["Quarterly notes", "Nothing secret on this page."], ["Page two is plain as well."]],
        info=producer))
    write("pdf-key-page3.pdf", make_pdf(
        [["Setup guide"], ["Step two: open the dashboard."], ["Use this key: " + KEY_A, "Then restart."]],
        info=producer))
    write("pdf-author.pdf", make_pdf(
        [["A plain page."]],
        info={"Author": "Jane Doe", **producer}))
    write("pdf-author-blank.pdf", make_pdf(
        [["A plain page."]],
        info={"Author": "   ", **producer}))
    write("pdf-xmp-creator.pdf", make_pdf(
        [["A plain page."]],
        info=producer, xmp_creator="Jane Doe"))
    write("pdf-email-in-subject.pdf", make_pdf(
        [["A plain page."]],
        info={"Subject": "Questions to " + EMAIL, **producer}))

    write("zip-clean.zip", make_zip([
        ("README.md", b"# Project\n\nNothing secret here.\n"),
        (".env.example", b"API_KEY=\nDATABASE_URL=\n"),
        ("src/main.swift", b'print("hello")\n'),
    ]))
    write("zip-env.zip", make_zip([
        (".env", ("OPENAI=" + KEY_A + "\n").encode()),
        ("README.md", b"# Project\n"),
    ]))
    write("zip-config-keys.zip", make_zip([
        ("config/app.yml", ("primary: " + KEY_A + "\nfallback: " + KEY_B + "\n").encode()),
        ("src/app.js", b"console.log('ok')\n"),
    ]))
    write("zip-ssh.zip", make_zip([
        (".ssh/id_rsa", PRIVATE_KEY.encode()),
        (".ssh/id_rsa.pub", b"ssh-ed25519 AAAAfixture jane@laptop\n"),
        ("notes.txt", ("Write to " + EMAIL + "\n").encode()),
    ]))
    write("zip-nested.zip", make_zip([
        ("inner.zip", make_zip([(".env", ("OPENAI=" + KEY_A + "\n").encode())])),
        ("readme.txt", b"The inner archive isn't opened.\n"),
    ]))
    write("zip-binary.zip", make_zip([
        ("data.bin", b"\x00\x01\x02binary\x00" + KEY_A.encode() + b"\x00"),
        ("readme.txt", b"Binary entries aren't read.\n"),
    ]))


if __name__ == "__main__":
    main()
