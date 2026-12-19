# models_panel.py: the Turbine tab in the 3D View sidebar (press N) with the Export for console button
import os

import bpy


# the name the exported file will have for an object
def file_name_for(settings, obj):
    import export_for_console
    return settings.name.upper() if settings.name else export_for_console.file_name_of(obj)


class TURBINE_OT_export_console(bpy.types.Operator):
    bl_idname = "turbine.export_console"
    bl_label = "Export for console"
    bl_description = "Write the active object and its detail levels as one .MLP file"

    @classmethod
    def poll(cls, context):
        return context.active_object is not None and context.active_object.type == "MESH"

    def execute(self, context):
        import export_for_console
        settings = context.scene.turbine
        folder = bpy.path.abspath(settings.folder)
        if not folder:
            self.report({"ERROR"}, "Pick a folder first")
            return {"CANCELLED"}
        # a game's card/ folder (it has INFO.TXT): the model goes in its MODELS folder
        if os.path.isfile(os.path.join(folder, "INFO.TXT")):
            folder = os.path.join(folder, "MODELS")
        # distances that are 0 stay 0 in the pack so the game's defaults apply
        borders = [settings.near, settings.far] if settings.near > 0 or settings.far > 0 else None
        margin = settings.margin if settings.margin > 0 else None
        try:
            path = export_for_console.export_for_console(
                context.active_object, folder, settings.name.upper() or None,
                [1.0, settings.ratio1, settings.ratio2], borders, margin, settings.loose)
        except SystemExit as problem:
            self.report({"ERROR"}, str(problem))
            return {"CANCELLED"}
        self.report({"INFO"}, "Wrote " + path)
        return {"FINISHED"}


class TURBINE_PT_export(bpy.types.Panel):
    bl_label = "Export for console"
    bl_idname = "TURBINE_PT_export"
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "Turbine"

    def draw(self, context):
        layout = self.layout
        settings = context.scene.turbine
        obj = context.active_object
        if obj is None or obj.type != "MESH":
            layout.label(text="Select the model to export")
            return
        layout.label(text="Model: " + obj.name)
        layout.label(text="File: " + file_name_for(settings, obj) + ".MLP")
        layout.prop(settings, "folder")
        layout.prop(settings, "name")
        box = layout.box()
        box.label(text="Detail levels")
        box.prop(settings, "ratio1")
        box.prop(settings, "ratio2")
        box.label(text="Hand made: " + obj.name + "_LOD1, _LOD2")
        box = layout.box()
        box.label(text="Take over at (0 = default)")
        box.prop(settings, "near")
        box.prop(settings, "far")
        box.prop(settings, "margin")
        layout.prop(settings, "loose")
        layout.operator("turbine.export_console", icon="EXPORT")


CLASSES = (TURBINE_OT_export_console, TURBINE_PT_export)


def register():
    for cls in CLASSES:
        bpy.utils.register_class(cls)


def unregister():
    for cls in reversed(CLASSES):
        bpy.utils.unregister_class(cls)
