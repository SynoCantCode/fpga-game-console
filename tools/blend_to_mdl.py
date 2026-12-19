# AI generated
# turns the active blender object into a .MDL model for the console
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib
import bpy
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
# the scripts only other scripts call are in helpers
sys.path.insert(0, os.path.join(HERE, "helpers"))
import blend_to_trr as trr

OUT_PATH = sys.argv[sys.argv.index("--") + 1] if "--" in sys.argv else "MODEL.MDL"
MDL_VERSION = 2


# the picture plugged into a material, or None
def picture_of(material):
    if material is None or material.node_tree is None:
        return None
    for node in material.node_tree.nodes:
        if node.type == "TEX_IMAGE" and node.image is not None:
            return node.image
    return None


# write rgba bytes (top row first) as a png file
def write_png(path, rgba):
    h, w = rgba.shape[:2]
    rows = b"".join(b"\x00" + rgba[y].tobytes() for y in range(h))

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)))
        f.write(chunk(b"IDAT", zlib.compress(rows)))
        f.write(chunk(b"IEND", b""))


# the picture as the bytes of a .TTX, made by make_texture.py with the normal python
def texture_block(image, folder):
    w, h = image.size
    pixels = np.array(image.pixels[:], dtype=np.float32).reshape(h, w, image.channels)
    if image.channels < 4:
        solid = np.ones((h, w, 4 - image.channels), dtype=np.float32)
        pixels = np.concatenate([pixels, solid], axis=2)
    # blender keeps the bottom row first
    rgba = np.clip(np.round(pixels[::-1] * 255), 0, 255).astype(np.uint8)
    png = os.path.join(folder, "picture.png")
    out = os.path.join(folder, "picture.ttx")
    write_png(png, rgba)
    python = shutil.which("python") or shutil.which("py")
    if python is None:
        raise SystemExit("blend_to_mdl: python was not found to run make_texture.py")
    command = [python, os.path.join(HERE, "make_texture.py"), png, out]
    if image.get("blocky", 0):
        command.append("--blocky")
    env = {k: v for k, v in os.environ.items() if k not in ("PYTHONHOME", "PYTHONPATH")}
    done = subprocess.run(command, env=env, capture_output=True, text=True)
    if done.returncode != 0:
        raise SystemExit("blend_to_mdl: %s: %s" % (image.name, (done.stderr or done.stdout).strip()))
    with open(out, "rb") as f:
        return f.read()


# a .MAT block, shine and reflect from the material's custom properties
def material_block(material):
    shine = 0
    reflect = 0
    if material is not None:
        shine = max(0, min(3, int(material.get("shine", 0))))
        reflect = max(0, min(3, int(material.get("reflect", 0))))
    return b"RMAT" + struct.pack("<7I", 1, 0, shine, reflect, 0, 0, 0)


# the triangles of one material as 3 corners each, in the order a c b
def read_group(mesh, group, textured):
    uv_layer = mesh.uv_layers.active
    triangles = []
    for tri in group:
        corners = []
        for k in (0, 2, 1):
            normal = trr.corner_normal(mesh, tri, k)
            position = trr.convert_position(mesh.vertices[tri.vertices[k]].co)
            uv = (0, 0)
            if textured:
                uv = trr.convert_uv(uv_layer.data[tri.loops[k]].uv)
            corners.append((position, normal, uv))
        triangles.append(trr.near_zero(corners) if textured else corners)
    if textured:
        trr.warn_wide(triangles)
    return triangles


# 0 solid, 1 see through, 2 add, 3 darken, from the material's custom property
def blend_of(material):
    if material is None:
        return 0
    return max(0, min(3, int(material.get("blend", 0))))


# one color part from blender's linear 0 to 1 to the 0 to 255 you see in the color picker
def srgb_byte(linear):
    linear = max(0.0, min(1.0, linear))
    if linear <= 0.0031308:
        value = linear * 12.92
    else:
        value = 1.055 * (linear ** (1 / 2.4)) - 0.055
    return round(value * 255)


# the 24 bit color of a material's corners
# a material with a picture stays white so the picture shows as it is
# one without takes its base color, from the principled node or else the viewport color
def color_of(material, textured):
    if material is None or textured:
        return 0xFFFFFF
    color = material.diffuse_color
    if material.node_tree is not None:
        for node in material.node_tree.nodes:
            if node.type == "BSDF_PRINCIPLED":
                color = node.inputs["Base Color"].default_value
    return (srgb_byte(color[0]) << 16) | (srgb_byte(color[1]) << 8) | srgb_byte(color[2])


# how solid a material is, custom property alpha 0 to 1
def alpha_of(material):
    if material is None:
        return 255
    return max(0, min(255, round(float(material.get("alpha", 1.0)) * 255)))


# a .TRR block: header then the records, z order
def triangle_block(triangles, textured, blend, alpha, rgb, hide_back=False):
    records = []
    for corners in trr.sort_triangles(triangles):
        records.append(trr.pack_triangle(corners, textured, blend, alpha, rgb, hide_back))
        if textured:
            records.append(trr.pack_uv(corners))
    header = trr.make_header(len(records) * 64, len(triangles), len(records), textured)
    return header + b"".join(records)


# the material of each slot, and the triangles that use it
def group_by_material(mesh):
    materials = list(mesh.materials) or [None]
    groups = {}
    for tri in mesh.loop_triangles:
        index = min(tri.material_index, len(materials) - 1)
        groups.setdefault(index, []).append(tri)
    # solid parts first, then see through, the same picture next to each other so it is stored once
    def key(index):
        image = picture_of(materials[index])
        return (blend_of(materials[index]) != 0, image.name if image else "", index)
    return [(materials[i], groups[i]) for i in sorted(groups, key=key)]


def main():
    mesh = trr.get_mesh()
    blocks = []
    triangle_count = 0
    last_image = None
    with tempfile.TemporaryDirectory() as folder:
        for material, group in group_by_material(mesh):
            image = picture_of(material)
            textured = image is not None and mesh.uv_layers.active is not None
            if textured:
                # uv is counted in this picture's own texels
                trr.TEXTURE_WIDTH, trr.TEXTURE_HEIGHT = image.size
                if image.name != last_image:
                    blocks.append(texture_block(image, folder))
                    last_image = image.name
            blocks.append(material_block(material))
            # the GPU skips the back faces of a material unless it says hide_back = 0 (an open surface seen from both sides needs 0)
            hide_back = bool(material.get("hide_back", 1)) if material is not None else True
            blocks.append(triangle_block(read_group(mesh, group, textured), textured, blend_of(material), alpha_of(material), color_of(material, textured), hide_back))
            triangle_count += len(group)
    data = b"".join(blocks)
    header = b"RMDL" + struct.pack("<7I", MDL_VERSION, len(data), len(blocks), triangle_count, 0, 0, 0)
    with open(OUT_PATH, "wb") as f:
        f.write(header + data)
    print("export: %d triangles, %d blocks, %d bytes" % (triangle_count, len(blocks), 32 + len(data)))


if __name__ == "__main__":
    main()
