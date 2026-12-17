"""Produce an original, fixed synthetic image comparison set. No network access."""
import argparse
import hashlib
import json
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

from comparison import SCENES

SIZE = (768, 768)
PALETTES = (
    ("#e9e4d5", "#15454f", "#d17c49"),
    ("#d9e5db", "#23344c", "#a5423d"),
    ("#e2dded", "#392348", "#537b63"),
)


def label(draw, point, value, color, size):
    draw.text(point, value, fill=color, font=ImageFont.load_default(size), anchor="lt")


def text_fixture(scene, variant, colors):
    paper, ink, accent = colors
    image = Image.new("RGB", SIZE, ink)
    draw = ImageDraw.Draw(image)
    number = variant + 108
    original, target = f"LOT {number}", f"LOT {number+10}"
    instruction = "Replace the selected line and preserve its alignment, size, material, and nearby text."
    if scene == "receipt":
        draw.rectangle((116, 37, 652, 735), fill=paper)
        label(draw, (175, 116), "SAMPLE MARKET", ink, 38)
        for y, line in ((225, "ITEM       AMOUNT"), (450, "TOTAL     $12.60"), (560, "THANK YOU")):
            label(draw, (175, y), line, ink, 33)
        original, target = f"TAX   {number / 100:.2f}", f"TAX   {(number + 5) / 100:.2f}"
    elif scene in ("embossed", "curved_pack"):
        draw.rounded_rectangle((103, 97, 665, 691), radius=65, fill=paper, outline=accent, width=6)
        if scene == "curved_pack":
            for x in range(111, 657):
                light = round(10 + 28 * (1 - abs(x - 384) / 274))
                draw.line((x, 179, x, 605), fill=(90 + light, 114 + light, 119 + light), width=1)
        else:
            for y in range(176, 611):
                light = round(23 + 14 * (1 - abs(y - 395) / 219))
                draw.line((110, y, 658, y), fill=(112 + light, 115 + light, 117 + light), width=1)
        label(draw, (192, 220), "NORTH / SERIES A", "#ffffff", 31)
        label(draw, (198, 490), "DEMO LABEL", "#ffffff", 31)
    elif scene in ("signage", "translation"):
        draw.rounded_rectangle((62, 125, 706, 591), radius=38, fill=paper, outline=accent, width=15)
        draw.rounded_rectangle((93, 153, 675, 564), radius=24, outline=accent, width=3)
        label(draw, (170, 217), f"GALLERY {variant+1:02}", ink, 38)
        label(draw, (170, 477), "9:00 - 17:00", ink, 35)
        if scene == "translation":
            original, target = (
                ("ENTREE", "ENTRANCE"), ("SORTIE", "EXIT"), ("OUVERT", "OPEN")
            )[variant]
            instruction = "Translate only the selected French sign into English and preserve the frame and opening hours."
        else:
            original, target = (("WEST", "EAST"), ("LEVEL 2", "LEVEL 3"), ("HALL B", "HALL C"))[variant]
    else:
        draw.rectangle((103, 62, 665, 710), fill=paper)
        label(draw, (165, 139), "TRAINING FORM", ink, 36)
        draw.line((165, 196, 594, 196), fill=accent, width=4)
        label(draw, (165, 235), "STATION / REFERENCE", ink, 28)
        label(draw, (165, 475), "DEMONSTRATION ONLY", ink, 32)
        for y in (535, 580, 625):
            draw.line((165, y, 594, y), fill=accent, width=2)
    if scene == "embossed":
        label(draw, (192, 332), original, "#b4b7bb", 55)
        label(draw, (190, 330), original, "#34383c", 55)
    else:
        label(draw, (190, 330), original, ink if scene != "curved_pack" else "#f9f7ee", 55)
    protected = [[150, 205, 597, 279], [150, 462, 590, 520]]
    if scene == "receipt":
        protected = [[150, 105, 595, 167], [150, 438, 595, 492]]
    return image, dict(instruction=instruction, selection=[160, 310, 590, 404],
                       protected=protected, before=original, target=target, ocr_lang="eng")


def photo_fixture(scene, variant, colors):
    paper, ink, accent = colors
    image = Image.new("RGB", SIZE, paper)
    draw = ImageDraw.Draw(image)
    surfaces = {"photo_remove": "#b0a58d", "photo_replace": "#a29a91",
                "photo_background": "#9fa787", "photo_global": "#b7a79b"}
    draw.rectangle((0, 544, 768, 768), fill=surfaces[scene])
    for y in (565, 615, 680, 755):
        draw.line((0, y, 768, y), fill="#968b79", width=2)
    draw.ellipse((357, 492, 661, 592), fill="#766c5b")
    draw.rounded_rectangle((403, 267, 620, 552), 27, fill=ink)
    draw.rectangle((407, 350, 616, 458), fill=paper)
    label(draw, (433, 378), f"NORTH {variant + 1}", ink, 30)
    draw.ellipse((115, 481, 346, 551), fill="#817663")
    if variant == 0:
        draw.rounded_rectangle((144, 343, 313, 513), 17, fill=accent)
    elif variant == 1:
        draw.ellipse((144, 343, 313, 513), fill=accent)
    else:
        draw.polygon([(144, 508), (230, 341), (313, 508)], fill=accent)
    if scene == "photo_remove":
        instruction = "Remove the small object on the left and its shadow. Extend the backdrop and tabletop texture through the gap. Keep the bottle and NORTH label intact."
    elif scene == "photo_replace":
        instruction = "Replace the small left-hand object with a matte blue ceramic cup. Match perspective, scale and contact shadow. Keep the bottle and NORTH label intact."
    elif scene == "photo_background":
        instruction = "Replace the wall and tabletop with a warm gray studio backdrop. Preserve both objects, their edges, and the NORTH label."
    else:
        instruction = "Give the entire picture a warmer editorial color grade with soft contrast. Retain the two objects, framing and legible NORTH label without moving or replacing them."
    return image, dict(instruction=instruction,
                       selection=None if scene in ("photo_background", "photo_global") else [109, 329, 356, 558],
                       protected=[] if scene == "photo_global" else [[403, 270, 620, 550]] +
                       ([[145, 347, 310, 509]] if scene == "photo_background" else []))


def create(directory, agents=SCENES):
    directory.mkdir(parents=True, exist_ok=True)
    digests = {}
    for agent in agents:
        scenes = SCENES[agent]
        cases = []
        for scene in sorted(scenes):
            for variant, colors in enumerate(PALETTES):
                if agent == "text":
                    image, fields = text_fixture(scene, variant, colors)
                else:
                    image, fields = photo_fixture(scene, variant, colors)
                sample = f"{scene}-{variant + 1}"
                path = directory / f"{sample}.png"
                image.save(path)
                cases.append(dict(id=sample, scene=scene, image=path.name,
                                  sha256=hashlib.sha256(path.read_bytes()).hexdigest(), **fields))
        manifest = json.dumps(dict(agent=agent, version="snapocr-synthetic-074-v1", cases=cases),
                              sort_keys=True, ensure_ascii=False).encode()
        digest = hashlib.sha256(manifest).hexdigest()
        (directory / f"{digest}.json").write_bytes(manifest)
        digests[agent] = digest
    return digests


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    print(json.dumps(create(parser.parse_args().output)))
