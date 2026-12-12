# blend_to_mdl.py
# turns the active blender object into a .MDL file for the console
import struct
import sys
import bpy

OUT_PATH = sys.argv[sys.argv.index("--") + 1] if "--" in sys.argv else "CUBE.MDL"
# the texture size the uv is counted in
TEXTURE_WIDTH = 256 # temp
TEXTURE_HEIGHT = 256 # temp

# gpu numbers
ONE = 65536
NORMAL_ONE = 512
KIND_TRIANGLE = 2
KIND_UV = 9
SOLID = 0x07
LIT = 0x10
HAS_UV = 0x40
WHITE = 0xFFFFFFFF







# the mesh
# the active object's mesh with its triangle list ready
def get_mesh():
    mesh = bpy.context.active_object.data
    mesh.calc_loop_triangles()
    return mesh











#converting numbers
# keep value between low and high
def cap(value, low, high):
    return max(low, min(high, value))


# blender x y z to console x y z in q16.16
def convert_position(co):
    x = round(co.x * ONE)
    y = round(co.z * ONE) # swap y and z for console
    z = round(co.y * ONE) # swap y and z for console
    return (x, y, z)


# blender normal to console normal, 512 = 1.0
def convert_normal(n):
    x = cap(round(n.x * NORMAL_ONE), -512, 511)
    y = cap(round(n.z * NORMAL_ONE), -512, 511)
    z = cap(round(n.y * NORMAL_ONE), -512, 511)
    return (x, y, z)


# blender uv to console uv, 256 = one texel, v flipped
def convert_uv(uv):
    u = round(uv.x * TEXTURE_WIDTH * 256)
    v = round((1 - uv.y) * TEXTURE_HEIGHT * 256)
    return (u, v)







# reading the triangles
# every triangle as 3 corners in the order a c b
# each corner is position normal uv
def read_triangles(mesh):
    uv_layer = mesh.uv_layers.active
    triangles = []
    for tri in mesh.loop_triangles:
        normal = convert_normal(tri.normal)
        corners = []
        for k in (0, 2, 1):
            position = convert_position(mesh.vertices[tri.vertices[k]].co)
            uv = (0, 0)
            if uv_layer is not None:
                uv = convert_uv(uv_layer.data[tri.loops[k]].uv)
            corners.append((position, normal, uv))
        triangles.append(corners)
    return triangles











# packing records
# a normal as its 10 bits
def normal_field(n):
    return n & 0x3FF


# one 64 byte TRIANGLE record (like the command)
def pack_triangle(corners, has_uv):
    words = []
    # words 0 to 8: the corners
    for position, normal, uv in corners:
        words.extend(position)
    # words 9 to 11: the colors
    words.extend([WHITE, WHITE, WHITE])
    # the 9 normals as 10 bit fields
    n = []
    for position, normal, uv in corners:
        n.extend(normal_field(value) for value in normal)
    switches = SOLID | LIT
    if has_uv:
        switches = switches | HAS_UV
    # words 12 to 15: switches normals blend kind
    words.append(switches | (n[0] << 8) | (n[1] << 18) | (n[2] << 28))
    words.append((n[2] >> 4) | (n[3] << 6) | (n[4] << 16) | (n[5] << 26))
    words.append((n[5] >> 6) | (n[6] << 4) | (n[7] << 14) | (n[8] << 24))
    words.append((n[8] >> 8) | (KIND_TRIANGLE << 28))
    # negative numbers as 32 bit words
    words = [word & 0xFFFFFFFF for word in words]
    return struct.pack("<16I", *words)


# one 64 byte UV record
def pack_uv(corners):
    words = []
    for position, normal, uv in corners:
        words.extend(uv)
    words.extend([0] * 9)
    words.append(KIND_UV << 28)
    words = [word & 0xFFFFFFFF for word in words]
    return struct.pack("<16I", *words)








# the file
# the 32 byte RMDL header
def make_header(data_bytes, triangle_count, record_count, has_uv):
    flags = 1 if has_uv else 0
    return b"RMDL" + struct.pack("<7I", 1, data_bytes, triangle_count, record_count, flags, 0, 0)


# header then records into the file
def write_file(path, header, records):
    with open(path, "wb") as f:
        f.write(header)
        for record in records:
            f.write(record)








# clifford main

def main():
    mesh = get_mesh()
    has_uv = mesh.uv_layers.active is not None
    triangles = read_triangles(mesh)
    records = []
    for corners in triangles:
        records.append(pack_triangle(corners, has_uv))
        if has_uv:
            records.append(pack_uv(corners))
    data_bytes = len(records) * 64
    header = make_header(data_bytes, len(triangles), len(records), has_uv)
    write_file(OUT_PATH, header, records)
    print("export: %d triangles, %d records, %d bytes" % (len(triangles), len(records), 32 + data_bytes))


main() # python bro