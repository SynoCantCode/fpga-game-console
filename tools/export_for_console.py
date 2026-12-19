# export_for_console.py: the active object as NAME.MLP with every detail level
# usage: blender FILE.blend --background --python tools/export_for_console.py -- OUTFOLDER [--name SHIP] [--ratios 1,0.5,0.25] [--borders 8,20] [--margin 1.0] [--loose]
import os
import re
import shutil
import sys
import tempfile

import bpy

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
# the scripts only other scripts call are in helpers
sys.path.insert(0, os.path.join(HERE, "helpers"))
import blend_to_lods


# 7 capital letters or digits at most from the object's name
def file_name_of(obj):
    letters = re.sub(r"[^A-Za-z0-9]", "", obj.name).upper()
    return letters[:7] or "MODEL"


# the object's levels as one pack in the folder, and the loose level files too when loose is true
# gives back the path of the pack
def export_for_console(source, folder, name=None, ratios=None, borders=None, margin=None, loose=False):
    name = name or file_name_of(source)
    os.makedirs(folder, exist_ok=True)
    with tempfile.TemporaryDirectory() as scratch:
        written = blend_to_lods.export_levels(source, os.path.join(scratch, name), ratios, False, borders, margin, True)
        pack_path = os.path.join(folder, name + ".MLP")
        for path in written:
            if path.endswith(".MLP") or loose:
                shutil.copy(path, os.path.join(folder, os.path.basename(path)))
    return pack_path


def read_arguments():
    words = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    if len(words) == 0:
        raise SystemExit("export_for_console: give the output folder after the two dashes")
    options = {"folder": words[0], "name": None, "ratios": None, "borders": None, "margin": None, "loose": "--loose" in words}
    if "--name" in words:
        options["name"] = words[words.index("--name") + 1].upper()
    if "--ratios" in words:
        options["ratios"] = [float(text) for text in words[words.index("--ratios") + 1].split(",")]
    if "--borders" in words:
        options["borders"] = [float(text) for text in words[words.index("--borders") + 1].split(",")]
    if "--margin" in words:
        options["margin"] = float(words[words.index("--margin") + 1])
    return options


def main():
    options = read_arguments()
    source = bpy.context.active_object
    if source is None:
        raise SystemExit("export_for_console: there is no active object, select the model and save the .blend")
    pack_path = export_for_console(source, **options)
    print("export_for_console: wrote %s" % pack_path)


if __name__ == "__main__":
    main()
