# scene_panel.py: the Console thing panel in the Object tab, the Console world panel in the Scene tab and the Export scene button
import bpy

# the object's custom properties and the value a new one gets: name, default, what it does
THING = [
    ("console_lod", 1, "1 exports a model pack with detail levels (.MLP), 0 a plain model (.MDL)"),
    ("console_physics", 0, "1 makes it a thing that falls and hits, 0 makes it scenery that never moves"),
    ("console_shape", "none", "the hitbox: ball box cylinder mesh or none, its size is the object's size, mesh uses the model's own triangles and never moves"),
    ("console_detail", "full", "how much work physics does: full or cheap (the flat chip shortcut, much cheaper in a pile)"),
    ("console_bounce", 0.0, "how much speed a hit keeps, 0.0 uses the game's own"),
    ("console_grip", 0.0, "how hard a touch holds against sliding, 0.0 uses the game's own"),
    ("console_friction", 0.0, "how fast it slows sliding on the floor, 0.0 uses the game's own"),
    ("console_mass", 0.0, "how heavy, 0.0 uses the game's own"),
    ("console_settle", 0.0, "how quickly it comes to rest, 0.0 picks by shape"),
    ("console_asleep", 0, "1 starts it at rest until something hits it"),
    ("console_sky", 0, "1 keeps it centered on the camera so it is always the same distance away"),
    ("console_no_cull", 0, "1 draws it even when the camera cannot see it"),
    ("console_hidden", 0, "1 does not draw it at the start"),
    ("console_skip", 0, "1 leaves it out of the scene file"),
]

# the scene's custom properties
WORLD = [
    ("console_gravity", 40.0, "how fast things fall"),
    ("console_floor", 0.0, "the floor's height"),
    ("console_room_low", [-10.0, -10.0, 0.0], "the low corner of the room: x y and z in Blender"),
    ("console_room_high", [10.0, 10.0, 100.0], "the high corner of the room: x y and z in Blender"),
    ("console_background", "FF1C2230", "the background color as AARRGGBB in hex"),
]


# give an item the custom properties, the ones it already has keep their values
def add_properties(item, table):
    for name, default, words in table:
        if name not in item:
            item[name] = default
        item.id_properties_ui(name).update(description=words)


class TURBINE_OT_add_thing(bpy.types.Operator):
    bl_idname = "turbine.add_thing"
    bl_label = "Add console thing"
    bl_description = "Add the console's thing settings to this object"

    @classmethod
    def poll(cls, context):
        return context.active_object is not None and context.active_object.type == "MESH"

    def execute(self, context):
        add_properties(context.active_object, THING)
        return {"FINISHED"}


class TURBINE_OT_add_world(bpy.types.Operator):
    bl_idname = "turbine.add_world"
    bl_label = "Add console world"
    bl_description = "Add gravity, floor, room and background to this scene"

    def execute(self, context):
        add_properties(context.scene, WORLD)
        return {"FINISHED"}


class TURBINE_OT_export_scene(bpy.types.Operator):
    bl_idname = "turbine.export_scene"
    bl_label = "Export scene"
    bl_description = "Write the whole scene as a .SCN file and a model file for each different model"

    def execute(self, context):
        import blend_to_scn
        settings = context.scene.turbine
        folder = bpy.path.abspath(settings.folder)
        if not folder:
            self.report({"ERROR"}, "Pick a folder first")
            return {"CANCELLED"}
        try:
            path = blend_to_scn.export_scene(context.scene, folder, settings.scene_name.upper() or "SCENE", settings.scene_models)
        except (SystemExit, ValueError) as problem:
            self.report({"ERROR"}, str(problem))
            return {"CANCELLED"}
        self.report({"INFO"}, "Wrote " + path)
        return {"FINISHED"}


class TURBINE_PT_thing(bpy.types.Panel):
    bl_label = "Console thing"
    bl_idname = "TURBINE_PT_thing"
    bl_space_type = "PROPERTIES"
    bl_region_type = "WINDOW"
    bl_context = "object"

    @classmethod
    def poll(cls, context):
        return context.object is not None and context.object.type == "MESH"

    def draw(self, context):
        layout = self.layout
        obj = context.object
        if "console_physics" not in obj:
            layout.label(text="No console settings yet")
            layout.operator("turbine.add_thing")
            return
        for name, default, words in THING:
            if name in obj:
                layout.prop(obj, '["%s"]' % name, text=name[len("console_"):].replace("_", " ").capitalize())
        layout.label(text="Also: console_model, console_name, console_gravity")


class TURBINE_PT_world(bpy.types.Panel):
    bl_label = "Console world"
    bl_idname = "TURBINE_PT_world"
    bl_space_type = "PROPERTIES"
    bl_region_type = "WINDOW"
    bl_context = "scene"

    def draw(self, context):
        layout = self.layout
        scene = context.scene
        if "console_gravity" not in scene:
            layout.label(text="No console world yet")
            layout.operator("turbine.add_world")
            return
        for name, default, words in WORLD:
            if name in scene:
                layout.prop(scene, '["%s"]' % name, text=name[len("console_"):].replace("_", " ").capitalize())


class TURBINE_PT_scene_export(bpy.types.Panel):
    bl_label = "Export scene"
    bl_idname = "TURBINE_PT_scene_export"
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "Turbine"

    def draw(self, context):
        layout = self.layout
        settings = context.scene.turbine
        layout.prop(settings, "folder")
        layout.prop(settings, "scene_name")
        layout.prop(settings, "scene_models")
        layout.operator("turbine.export_scene", icon="EXPORT")


CLASSES = (TURBINE_OT_add_thing, TURBINE_OT_add_world, TURBINE_OT_export_scene, TURBINE_PT_thing, TURBINE_PT_world, TURBINE_PT_scene_export)


def register():
    for cls in CLASSES:
        bpy.utils.register_class(cls)


def unregister():
    for cls in reversed(CLASSES):
        bpy.utils.unregister_class(cls)
