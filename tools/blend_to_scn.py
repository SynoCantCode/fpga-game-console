# blend_to_scn.py: the whole Blender scene as NAME.SCN plus a model file for each model
# usage: blender FILE.blend --background --python tools/blend_to_scn.py -- OUTFOLDER/NAME [--no-models]
import os
import sys
import tempfile

import bpy

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
# the scripts only other scripts call are in helpers
sys.path.insert(0, os.path.join(HERE, "helpers"))
import export_for_console
import scene_convert
import scene_file


# the custom properties of a Blender thing as a plain dictionary, lists for the arrays
def props_of(item):
    props = {}
    for key in item.keys():
        if key.startswith("console_"):
            value = item[key]
            if hasattr(value, "to_list"):
                value = value.to_list()
            props[key] = value
    return props


# does the scene use this object: a mesh that is not a detail level and not skipped
def is_in_scene(obj):
    if obj.type != "MESH":
        return False
    if "_LOD" in obj.name.upper():
        return False
    return not bool(obj.get("console_skip", False))


# the plain description scene_convert.record_from_object takes
def description_of(obj):
    matrix = obj.matrix_world
    rotation = matrix.to_3x3().normalized()
    return {
        "object_name": obj.name,
        "mesh_name": obj.data.name,
        "location": tuple(matrix.translation),
        "matrix": [list(row) for row in rotation],
        "scale": tuple(matrix.to_scale()),
        "dimensions": tuple(obj.dimensions),
        "props": props_of(obj),
    }


# every record of the scene, and the first object of each different model so its file can be written
def read_scene(scene):
    records = []
    models = {}
    for obj in scene.objects:
        if not is_in_scene(obj):
            continue
        record = scene_convert.record_from_object(description_of(obj))
        records.append(record)
        models.setdefault(record["model"], obj)
    return records, models


# write one model file into the folder: a model pack with detail levels, or a plain model when the file name ends in .MDL
def write_model(obj, model, folder):
    stem = model[:model.rindex(".")]
    if model.upper().endswith(".MLP"):
        export_for_console.export_for_console(obj, folder, stem)
        return
    import blend_to_lods
    blend_to_lods.export_levels(obj, os.path.join(folder, stem), [1.0], False, None, None, False)


# true when folder is a game's card/ folder (it has the game's INFO.TXT)
def is_game_card(folder):
    return os.path.isfile(os.path.join(folder, "INFO.TXT"))


# write NAME.SCN into the folder and, unless with_models is false, the model file of every model the scene uses
# a game's card/ folder gets the scene in SCENES/ and the models in MODELS/, and the scene names them MODELS/NAME.MLP
# any other folder gets everything side by side
# gives back the path of the scene file
def export_scene(scene, folder, name, with_models=True):
    records, models = read_scene(scene)
    world = scene_convert.world_from_props(props_of(scene))
    scene_folder = folder
    model_folder = folder
    if is_game_card(folder):
        scene_folder = os.path.join(folder, "SCENES")
        model_folder = os.path.join(folder, "MODELS")
        for record in records:
            record["model"] = "MODELS/" + record["model"]
    os.makedirs(scene_folder, exist_ok=True)
    os.makedirs(model_folder, exist_ok=True)
    if with_models:
        for model, obj in models.items():
            write_model(obj, model, model_folder)
    path = os.path.join(scene_folder, name + ".SCN")
    with open(path, "wb") as f:
        f.write(scene_file.pack(world, records))
    return path


def main():
    words = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    with_models = "--no-models" not in words
    words = [word for word in words if word != "--no-models"]
    if len(words) != 1:
        raise SystemExit("blend_to_scn: give OUTFOLDER/NAME after the two dashes")
    folder, name = os.path.split(words[0])
    path = export_scene(bpy.context.scene, folder or ".", name.upper(), with_models)
    print("blend_to_scn: wrote " + path)


if __name__ == "__main__":
    main()
