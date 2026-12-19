# scene_convert.py: a Blender object's settings to a scene record
# no Blender code here so it can be tested alone
# blender has z up and the console has y up so y and z swap
# the console_ settings are listed in tools/README.md
import math
import re

import scene_file

SHAPES = {"ball": scene_file.SHAPE_BALL, "box": scene_file.SHAPE_BOX, "cylinder": scene_file.SHAPE_CYLINDER, "mesh": scene_file.SHAPE_MESH, "none": scene_file.SHAPE_NONE}


# a spot or a direction from blender's order to the console's: y and z swap
def swap(x, y, z):
    return (x, z, y)


# a letter or digit name, 7 letters at most, like the exporter makes for a model file
def file_stem(text):
    letters = re.sub(r"[^A-Za-z0-9]", "", text).upper()
    return letters[:7] or "MODEL"


# the thing's name: letters digits and underscores, 11 at most
def thing_name(text):
    letters = re.sub(r"[^A-Za-z0-9_]", "", text)
    return letters[:11]


# the console's axes from a blender turn: matrix is 3 rows of 3 numbers, its columns are the object's own x y and z sides in the blender world
# the console's x side is blender's x, its up side is blender's z and its ahead side is blender's y
# gives (xx, xy, xz, yx, yy, yz, zx, zy, zz) like orient.Axes
def console_axes(matrix):
    side_x = swap(matrix[0][0], matrix[1][0], matrix[2][0])
    side_y = swap(matrix[0][2], matrix[1][2], matrix[2][2])
    side_z = swap(matrix[0][1], matrix[1][1], matrix[2][1])
    return side_x + side_y + side_z


# yaw, pitch and roll of a set of axes, the same as orient.angles_from_axes
def angles_from_axes(axes):
    xx, xy, xz, yx, yy, yz, zx, zy, zz = axes
    level = math.hypot(zx, zz)
    pitch = math.atan2(-zy, level)
    if level < 0.0001:
        return math.atan2(-xz, xx), pitch, 0.0
    return math.atan2(zx, zz), pitch, math.atan2(xy, yy)


# the axes yaw then pitch then roll make, the same as orient.axes_from_angles
def axes_from_angles(yaw, pitch, roll):
    cy, sy = math.cos(yaw), math.sin(yaw)
    cp, sp = math.cos(pitch), math.sin(pitch)
    cr, sr = math.cos(roll), math.sin(roll)
    return (cy * cr + sy * sp * sr, cp * sr, cy * sp * sr - sy * cr,
            sy * sp * cr - cy * sr, cp * cr, sy * sr + cy * sp * cr,
            sy * cp, -sp, cy * cp)


# the hitbox of an object from its size in blender: dims is (x, y, z) in blender's order
# a box takes all three sides, a cylinder stands on its up side with the wider of the other two as its width, a ball takes the biggest side
def hitbox_from_size(shape, dims):
    wide, tall, deep = swap(dims[0], dims[1], dims[2])
    if shape == scene_file.SHAPE_BOX:
        return wide, tall, deep
    if shape == scene_file.SHAPE_CYLINDER:
        return max(wide, deep) / 2.0, tall, 0.0
    if shape == scene_file.SHAPE_BALL:
        return max(wide, tall, deep) / 2.0, 0.0, 0.0
    return 0.0, 0.0, 0.0


# true when a custom property is on
def flag_of(props, key):
    return bool(props.get(key, False))


# the model file name of an object: the stem is the mesh's name so linked duplicates share one, the ending says whether it has detail levels
def model_name_of(thing):
    props = thing["props"]
    if props.get("console_model"):
        return props["console_model"]
    ending = ".MLP" if props.get("console_lod", True) else ".MDL"
    return file_stem(thing["mesh_name"]) + ending


# a scene record from a plain description of an object
# thing is a dict with: object_name, mesh_name, location (x y z), matrix (3 by 3), scale (x y z), dimensions (x y z, with the scale in), props (its custom properties)
def record_from_object(thing):
    props = thing["props"]
    record = scene_file.new_record(model_name_of(thing), thing_name(props.get("console_name") or thing["object_name"]))
    record["x"], record["y"], record["z"] = swap(*thing["location"])
    axes = console_axes(thing["matrix"])
    record["yaw"], record["pitch"], record["roll"] = angles_from_axes(axes)
    record["wide"], record["tall"], record["deep"] = swap(*thing["scale"])
    shape_name = str(props.get("console_shape", "none")).lower()
    if shape_name not in SHAPES:
        raise ValueError("%s: console_shape must be ball box cylinder mesh or none, not %s" % (thing["object_name"], shape_name))
    record["shape"] = SHAPES[shape_name]
    record["size_a"], record["size_b"], record["size_c"] = hitbox_from_size(record["shape"], thing["dimensions"])
    record["bounce"] = float(props.get("console_bounce", 0.0))
    record["grip"] = float(props.get("console_grip", 0.0))
    record["friction"] = float(props.get("console_friction", 0.0))
    record["mass"] = float(props.get("console_mass", 0.0))
    record["settle"] = float(props.get("console_settle", 0.0))
    flags = 0
    # a mesh hitbox never moves, whatever console_physics says
    if not flag_of(props, "console_physics") or record["shape"] == scene_file.SHAPE_MESH:
        flags |= scene_file.FLAG_STATIC
    if flag_of(props, "console_asleep"):
        flags |= scene_file.FLAG_ASLEEP
    if flag_of(props, "console_sky"):
        flags |= scene_file.FLAG_SKY | scene_file.FLAG_STATIC | scene_file.FLAG_NO_CULL
    if flag_of(props, "console_no_cull"):
        flags |= scene_file.FLAG_NO_CULL
    if flag_of(props, "console_hidden"):
        flags |= scene_file.FLAG_HIDDEN
    detail = str(props.get("console_detail", "full")).lower()
    if detail == "cheap":
        flags |= scene_file.FLAG_CHEAP
    elif detail != "full":
        raise ValueError("%s: console_detail must be full or cheap, not %s" % (thing["object_name"], detail))
    if "console_gravity" in props:
        flags |= scene_file.FLAG_OWN_GRAVITY
        record["gravity"] = float(props["console_gravity"])
    record["flags"] = flags
    return record


# the world from the scene's custom properties
def world_from_props(props):
    world = scene_file.new_world()
    world["gravity"] = float(props.get("console_gravity", 0.0))
    if "console_floor" in props:
        world["floor"] = float(props["console_floor"])
    if "console_room_low" in props and "console_room_high" in props:
        low = swap(*[float(v) for v in props["console_room_low"]])
        high = swap(*[float(v) for v in props["console_room_high"]])
        world["room"] = (low[0], high[0], low[1], high[1], low[2], high[2])
    if "console_background" in props:
        world["background"] = int(str(props["console_background"]), 16)
    return world
