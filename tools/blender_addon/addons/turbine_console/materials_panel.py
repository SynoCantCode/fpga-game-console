# materials_panel.py: the Console look panel in the Material tab
import bpy
from bpy.props import BoolProperty

# the material's custom properties and the value a new material gets: name, default, smallest, biggest, what it does
LOOK = [
    ("shine", 0, 0, 3, "how glossy: 0 none, 3 a sharp highlight"),
    ("reflect", 0, 0, 3, "how mirror like: 0 none, 3 the strongest, it costs pixels"),
    ("blend", 0, 0, 3, "0 solid, 1 see through, 2 add, 3 darken"),
    ("alpha", 1.0, 0.0, 1.0, "how solid, used with blend"),
    ("hide_back", 1, 0, 1, "1 skips the back faces, 0 draws both sides (an open flat surface needs 0)"),
]


# give a material the console's custom properties, the ones it already has keep their values
def add_look(material):
    for name, default, low, high, words in LOOK:
        if name not in material:
            material[name] = default
        ui = material.id_properties_ui(name)
        if isinstance(default, float):
            ui.update(min=low, max=high, description=words)
        else:
            ui.update(min=low, max=high, description=words)


class TURBINE_OT_add_look(bpy.types.Operator):
    bl_idname = "turbine.add_look"
    bl_label = "Add console look"
    bl_description = "Add shine, reflect, blend, alpha and hide_back to this material"

    all_materials: BoolProperty(name="Every material of the object", default=False)

    @classmethod
    def poll(cls, context):
        return context.active_object is not None and context.active_object.type == "MESH"

    def execute(self, context):
        obj = context.active_object
        if self.all_materials:
            materials = [slot.material for slot in obj.material_slots if slot.material is not None]
        else:
            materials = [obj.active_material] if obj.active_material is not None else []
        if not materials:
            self.report({"ERROR"}, "The object has no material")
            return {"CANCELLED"}
        for material in materials:
            add_look(material)
        self.report({"INFO"}, "Console look added to %d material(s)" % len(materials))
        return {"FINISHED"}


class TURBINE_PT_look(bpy.types.Panel):
    bl_label = "Console look"
    bl_idname = "TURBINE_PT_look"
    bl_space_type = "PROPERTIES"
    bl_region_type = "WINDOW"
    bl_context = "material"

    @classmethod
    def poll(cls, context):
        return context.material is not None

    def draw(self, context):
        layout = self.layout
        material = context.material
        if "shine" not in material:
            layout.label(text="No console look yet")
            layout.operator("turbine.add_look")
            return
        for name, default, low, high, words in LOOK:
            if name not in material:
                continue
            layout.prop(material, '["%s"]' % name, text=name.replace("_", " ").capitalize())
        layout.label(text="Hide back 0 for flat open surfaces")
        row = layout.row()
        row.operator("turbine.add_look", text="Add to every material of this object").all_materials = True


CLASSES = (TURBINE_OT_add_look, TURBINE_PT_look)


def register():
    for cls in CLASSES:
        bpy.utils.register_class(cls)


def unregister():
    for cls in reversed(CLASSES):
        bpy.utils.unregister_class(cls)
