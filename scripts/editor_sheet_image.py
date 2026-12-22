#!/usr/bin/env python3
"""Join images into one labelled sheet: python3 scripts/editor_sheet_image.py out.png columns width file.png..."""
import sys
from pathlib import Path

from PIL import Image

out, cols, width, files = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4:]
tiles = [Image.open(f).convert("RGB") for f in files]
tiles = [t.resize((width, round(t.height * width / t.width)), Image.LANCZOS) for t in tiles]
h = max(t.height for t in tiles)
rows = (len(tiles) + cols - 1) // cols
sheet = Image.new("RGB", (cols * (width + 12) - 12, rows * (h + 12) - 12), "white")
for i, t in enumerate(tiles):
    sheet.paste(t, ((i % cols) * (width + 12), (i // cols) * (h + 12)))
sheet.save(out)
print(out, sheet.size, ", ".join(Path(f).stem for f in files))
