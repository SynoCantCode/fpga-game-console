# settings.py: the numbers the Turbine tab keeps in the scene
import bpy
from bpy.props import BoolProperty, FloatProperty, StringProperty


class TurbineSettings(bpy.types.PropertyGroup):
    folder: StringProperty(name="Folder", subtype="DIR_PATH", default="//console_files", options={"PATH_SUPPORTS_BLEND_RELATIVE"},
                           description="where the files go, // means the folder of the .blend. A game's card folder puts models in MODELS and scenes in SCENES")
    name: StringProperty(name="File name", default="",
                         description="7 letters or fewer, left empty it is the object's name in capitals")
    ratio1: FloatProperty(name="Level 1 triangles", default=0.5, min=0.02, max=1.0,
                          description="the share of the triangles of level 1, unless an object named NAME_LOD1 exists")
    ratio2: FloatProperty(name="Level 2 triangles", default=0.25, min=0.02, max=1.0,
                          description="the share of the triangles of level 2, unless an object named NAME_LOD2 exists")
    near: FloatProperty(name="Level 1 from", default=0.0, min=0.0, soft_max=100.0,
                        description="where level 1 takes over, in the model's own radii, 0 means the game's default")
    far: FloatProperty(name="Level 2 from", default=0.0, min=0.0, soft_max=200.0,
                       description="where level 2 takes over, in the model's own radii, 0 means the game's default")
    margin: FloatProperty(name="Margin", default=0.0, min=0.0, soft_max=10.0,
                          description="how far past a border before the level changes, 0 means the game's default")
    scene_name: StringProperty(name="Scene file name", default="SCENE",
                               description="7 letters or fewer, the scene is written as NAME.SCN next to the model packs")
    scene_models: BoolProperty(name="Also write the model files", default=True,
                               description="write a .MLP (or a plain .MDL) for each different model in the scene")
    loose: BoolProperty(name="Also keep the separate level files", default=False,
                        description="write NAME.MDL NAME1.MDL NAME2.MDL next to the pack")


def register():
    bpy.utils.register_class(TurbineSettings)


def unregister():
    bpy.utils.unregister_class(TurbineSettings)
