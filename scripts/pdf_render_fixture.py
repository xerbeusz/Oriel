"""Synthetic font regression PDF and the independent external PDF.js viewer."""

PDFJS_HASHES = {
    "build/pdf.mjs": "e668546e4f396e7769e141b7b0d09aed91c84e1752c7642a2fe87f335dfab84f",
    "build/pdf.worker.mjs": "a6a52b63b21b901a70c28d662c72716df14ffbfc4b54436747df333add0649cb",
}
VIEWER = b"""<!doctype html><meta charset=utf-8>
<style>html,body{margin:0;background:#eef3f8}canvas{display:block;margin:20px auto;background:white}</style>
<canvas id=page></canvas><script type=module>
import * as pdfjs from '/pdfjs/build/pdf.mjs';
pdfjs.GlobalWorkerOptions.workerSrc = '/pdfjs/build/pdf.worker.mjs';
const result = window.pdfProbe = {
    token:new URL(location.href).searchParams.get('token'),
    origin:location.origin, done:false
};
try {
    const pdf = await pdfjs.getDocument({
        url:'/font.pdf', standardFontDataUrl:'/pdfjs/standard_fonts/',
        cMapUrl:'/pdfjs/cmaps/', cMapPacked:true, wasmUrl:'/pdfjs/wasm/'
    }).promise;
    const page = await pdf.getPage(1);
    const viewport = page.getViewport({scale:1});
    const canvas = document.getElementById('page');
    canvas.width = Math.ceil(viewport.width);
    canvas.height = Math.ceil(viewport.height);
    await page.render({canvasContext:canvas.getContext('2d'),viewport}).promise;
    result.render = 'completed';
} catch (error) {
    result.render = 'error';
    result.error = {name:error.name,message:error.message,stack:error.stack};
} finally {
    result.rect = document.getElementById('page').getBoundingClientRect().toJSON();
    result.done = true;
}
</script>"""


def font_pdf(*, body=True, registration=False):
    """Explicit narrow glyph widths trigger PDF.js's canvas readback path."""
    drawing = [
        "1 1 1 rg 0 0 540 720 re f",
        "0 0 0 rg BT /F1 14 Tf 76 672 Td (STANDARD FONT HEADER) Tj ET",
        "0.85 0.5 0 RG 1 w 80 620 m 210 620 l S 80 400 m 230 400 l S",
    ]
    for y in range(380, 100, -40):
        drawing.append(f"0 0 0 rg 78 {y} 3 3 re f")
    if registration:
        # Distinct registration squares share a known PDF coordinate system with the body.
        drawing += ["0 1 0 rg 92 615 9 9 re f", "1 0 1 rg 200 475 9 9 re f"]
    for index, y in enumerate(range(580, 120, -40) if body else ()):
        drawing.append(
            f"0 0 0 rg BT /F2 18 Tf 100 {y} Td "
            f"(Wide glyphs with narrow PDF metrics - BODY LINE {index + 1}) Tj ET"
        )
    content = ("\n".join(drawing) + "\n").encode("ascii")
    widths = " ".join(["100"] * 95)
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 540 720] "
        b"/Resources << /Font << /F1 4 0 R /F2 5 0 R >> >> /Contents 7 0 R >>",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        (
            "<< /Type /Font /Subtype /Type1 /BaseFont /ArialNarrow "
            "/Encoding /WinAnsiEncoding /FirstChar 32 /LastChar 126 "
            f"/Widths [{widths}] /FontDescriptor 6 0 R >>"
        ).encode(),
        b"<< /Type /FontDescriptor /FontName /ArialNarrow /Flags 32 "
        b"/FontBBox [-166 -225 1000 931] /ItalicAngle 0 /Ascent 905 "
        b"/Descent -212 /CapHeight 718 /StemV 80 /MissingWidth 100 >>",
        f"<< /Length {len(content)} >>\nstream\n".encode() + content + b"endstream",
    ]
    data = bytearray(b"%PDF-1.4\n")
    offsets = []
    for number, obj in enumerate(objects, 1):
        offsets.append(len(data))
        data.extend(f"{number} 0 obj\n".encode() + obj + b"\nendobj\n")
    xref = len(data)
    data.extend(f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode())
    for offset in offsets:
        data.extend(f"{offset:010d} 00000 n \n".encode())
    data.extend(
        f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\n"
        f"startxref\n{xref}\n%%EOF\n".encode()
    )
    return bytes(data)
