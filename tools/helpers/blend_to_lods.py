# blend_to_lods.py: the active object as detail levels NAME.MDL NAME1.MDL NAME2.MDL
# usage: blender FILE.blend --background --python tools/helpers/blend_to_lods.py -- OUTFOLDER/NAME [--ratios 1,0.5,0.25] [--trr] [--borders 8,20] [--margin 1.0] [--pack]
import os
import sys

import bpy

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
# blend_to_mdl and make_mlp are one folder up in tools
sys.path.insert(0, os.path.join(HERE, ".."))
import blend_to_mdl as exporter
import blend_to_trr
import make_mlp

DEFAULT_RATIOS = [1.0, 0.5, 0.25]


# the words after the two dashes
def read_arguments():
    words = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    if len(words) == 0:
        raise SystemExit("blend_to_lods: give the output path and name after the two dashes, like OUT/CHIP")
    ratios = DEFAULT_RATIOS
    if "--ratios" in words:
        ratios = [float(text) for text in words[words.index("--ratios") + 1].split(",")]
    borders = None
    if "--borders" in words:
        borders = [float(text) for text in words[words.index("--borders") + 1].split(",")]
    margin = None
    if "--margin" in words:
        margin = float(words[words.index("--margin") + 1])
    return words[0], ratios, "--trr" in words, borders, margin, "--pack" in words


# a copy of the object with fewer triangles, the original is left alone
def decimated_copy(source, ratio):
    copy = source.copy()
    copy.data = source.data.copy()
    copy.name = source.name + "_AUTO"
    bpy.context.collection.objects.link(copy)
    make_active(copy)
    modifier = copy.modifiers.new("lod", "DECIMATE")
    modifier.decimate_type = "COLLAPSE"
    modifier.ratio = ratio
    modifier.use_collapse_triangulate = True
    bpy.ops.object.modifier_apply(modifier=modifier.name)
    return copy


def make_active(obj):
    bpy.ops.object.select_all(action="DESELECT")
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj


# the levels of an object as files: BASE.MDL BASE1.MDL BASE2.MDL (or .TRR) and with pack also BASE.MLP
# the temporary Decimate copies are removed again and the object is active again afterwards
# gives back the paths of the files it wrote
def export_levels(source, base, ratios=None, bare=False, borders=None, margin=None, pack=True):
    ratios = ratios or DEFAULT_RATIOS
    name = os.path.basename(base)
    if len(name) > 7:
        raise SystemExit("blend_to_lods: the name %s is longer than 7 letters" % name)
    written = []
    temporary = []
    try:
        for level, ratio in enumerate(ratios):
            hand_made = bpy.data.objects.get(source.name + "_LOD%d" % level)
            if level == 0:
                chosen = source
                how = "as it is"
            elif hand_made is not None:
                chosen = hand_made
                how = "hand made (%s)" % hand_made.name
            else:
                chosen = decimated_copy(source, ratio)
                temporary.append(chosen)
                how = "decimated to %d percent" % round(ratio * 100)
            make_active(chosen)
            print("level %d, %s:" % (level, how))
            # level 0 has no digit, the lower levels have 1 and 2
            digit = str(level) if level > 0 else ""
            ending = "TRR" if bare else "MDL"
            path = "%s%s.%s" % (base, digit, ending)
            if bare:
                blend_to_trr.OUT_PATH = path
                blend_to_trr.main()
            else:
                exporter.OUT_PATH = path
                exporter.main()
            written.append(path)
        if pack:
            files = [open(path, "rb").read() for path in written]
            pack_path = base + ".MLP"
            with open(pack_path, "wb") as f:
                f.write(make_mlp.pack(files, borders, margin))
            print("pack: %s" % pack_path)
            written.append(pack_path)
    finally:
        # the copies were only for the export, take them and their meshes out of the scene again
        for copy in temporary:
            mesh = copy.data
            bpy.data.objects.remove(copy)
            bpy.data.meshes.remove(mesh)
        make_active(source)
    return written


def main():
    base, ratios, bare, borders, margin, pack = read_arguments()
    export_levels(bpy.context.active_object, base, ratios, bare, borders, margin, pack)


if __name__ == "__main__":
    main()
