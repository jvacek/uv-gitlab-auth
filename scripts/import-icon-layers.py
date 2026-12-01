"""Copy the layer SVGs exported from design/logo.af into AppIcon.icon/Assets.

Affinity's layer slices carry a full-canvas frame rectangle (there only so every slice covers
the whole canvas) and a relative size. This removes the frame, gives each file a fixed
1024 x 1024 size and a viewBox on the frame, so all layers line up in Icon Composer.
icon.json, which holds the colours, glass and layer order, is left alone.

Usage: python3 scripts/import-icon-layers.py
"""

import re
from pathlib import Path

APP = Path(__file__).resolve().parent.parent
SOURCE = APP / "design"
ASSETS = APP / "AppIcon.icon" / "Assets"
FRAME = re.compile(
    r'<rect x="([\d.]+)" y="([\d.]+)" width="([\d.]+)" height="([\d.]+)" style="fill:none;"/>'
)


def clean(svg: str, name: str) -> str:
    frame = FRAME.search(svg)
    if frame is None:
        raise ValueError(
            f"{name}: no full-canvas frame rectangle; add one to the layer in Affinity"
        )
    x, y, width, height = frame.groups()
    svg = svg[: frame.start()] + svg[frame.end() :]
    svg = re.sub(
        r'width="100%" height="100%" viewBox="[^"]*"',
        f'width="1024" height="1024" viewBox="{x} {y} {width} {height}"',
        svg,
        count=1,
    )
    for unwanted in ("<image", "<text", "<filter"):
        if unwanted in svg:
            raise ValueError(
                f"{name}: contains {unwanted}>; export with Rasterise: Nothing and text as curves"
            )
    return svg


def main() -> None:
    ASSETS.mkdir(parents=True, exist_ok=True)
    for source in sorted(SOURCE.glob("*.svg")):
        (ASSETS / source.name).write_text(clean(source.read_text(), source.name))
        print(f"{source.name} -> {ASSETS.relative_to(APP)}/{source.name}")


if __name__ == "__main__":
    main()
