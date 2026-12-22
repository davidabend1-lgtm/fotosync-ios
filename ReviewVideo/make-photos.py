"""Macht aus den Motiven in Photos/ Fotos in iPhone-Grösse mit Aufnahmedatum: make-photos.py <Zielordner>"""
import datetime
import os
import sys

from PIL import Image, ImageOps

here = os.path.dirname(os.path.abspath(__file__))
out = sys.argv[1]
os.makedirs(out, exist_ok=True)
motifs = sorted(os.listdir(os.path.join(here, "Photos")))
today = datetime.datetime.now().replace(hour=15, minute=12, second=0, microsecond=0)
# Leichtes Rauschen wie bei echten Fotos: Die Dateien bekommen so mehrere MB und der
# Fortschritt der Sicherung ist einige Sekunden lang zu sehen.
noise = Image.effect_noise((3024, 4032), 14).convert("L")
number = 4200
for round_ in range(2):
    for i, name in enumerate(motifs):
        if number == 4220:
            break  # reicht für eine Sicherung von gut einer halben Minute
        source = Image.open(os.path.join(here, "Photos", name)).convert("RGB")
        zoom = 1 - 0.14 * round_
        w, h = source.size
        source = source.crop((int(w * (1 - zoom) / 2), int(h * (1 - zoom) / 2),
                              int(w * (1 + zoom) / 2), int(h * (1 + zoom) / 2)))
        photo = ImageOps.fit(source, noise.size, Image.LANCZOS)
        photo = Image.blend(photo, Image.merge("RGB", (noise,) * 3), 0.05)
        taken = today - datetime.timedelta(days=1 + number - 4200, minutes=17 * i)
        exif = Image.Exif()
        exif[0x010F], exif[0x0110] = "Apple", "iPhone Simulator"
        stamp = taken.strftime("%Y:%m:%d %H:%M:%S")
        exif[0x0132] = stamp
        exif.get_ifd(0x8769)[0x9003] = stamp
        exif.get_ifd(0x8769)[0x9004] = stamp
        photo.save(os.path.join(out, f"IMG_{number}.JPG"), quality=88, exif=exif)
        number += 1
