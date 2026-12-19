# turbine_console: a Blender add-on with buttons for the console, one file for each job
#   settings.py         the numbers the Turbine tab keeps (folder, level shares, distances)
#   models_panel.py     the Turbine tab in the 3D View sidebar: the Export for console button
#   materials_panel.py  the Console look panel in the Material tab: shine, reflect, blend, alpha, hide_back
#   scene_panel.py      the Console thing panel (Object tab), the Console world panel (Scene tab) and the Export scene button
# a new job gets a new file here and one line in MODULES below
# it uses the scripts in the tools folder, three folders up from this file, so keep the add-on where it is in the repo
# install: Edit > Preferences > File Paths > Script Directories > add the folder tools/blender_addon, restart Blender,
# then Edit > Preferences > Add-ons and tick Turbine console export (see tools/README.md)
bl_info = {
    "name": "Turbine console export",
    "author": "Turbine",
    "version": (1, 1, 0),
    "blender": (3, 0, 0),
    "location": "3D View sidebar, Turbine tab, and the Material tab",
    "description": "Export the active object and its detail levels as one .MLP file for the console, and set a material's shine, reflect, blend, alpha and hide_back",
    "category": "Import-Export",
}

import os
import sys

import bpy
from bpy.props import PointerProperty

# the scripts of the exporter are in the tools folder, three folders up from this file
TOOLS = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", ".."))
if TOOLS not in sys.path:
    sys.path.insert(0, TOOLS)
    sys.path.insert(0, os.path.join(TOOLS, "helpers"))

from . import settings, models_panel, materials_panel, scene_panel

# every file that has classes to register, in the order they are registered
MODULES = (settings, models_panel, materials_panel, scene_panel)


def register():
    for module in MODULES:
        module.register()
    bpy.types.Scene.turbine = PointerProperty(type=settings.TurbineSettings)


def unregister():
    del bpy.types.Scene.turbine
    for module in reversed(MODULES):
        module.unregister()
