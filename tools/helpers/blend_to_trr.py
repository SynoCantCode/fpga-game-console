# blend_to_trr.py
# turns the active blender object into a .TRR triangle records file for the console
import struct
import sys
import bpy

OUT_PATH = sys.argv[sys.argv.index("--") + 1] if "--" in sys.argv else "CUBE.TRR"
# the texture size the uv is counted in
TEXTURE_WIDTH = 256 # temp
TEXTURE_HEIGHT = 256 # temp

# gpu numbers
ONE = 65536
NORMAL_ONE = 512
KIND_TRIANGLE = 2
KIND_UV = 9
SOLID = 0x07
DEPTH_WRITE = 0x02
HIDE_BACK = 0x08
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


# the normal of one corner of a triangle
# a smooth face uses its corner's own normal so round things look round
# a flat face keeps its face normal so edges stay sharp
def corner_normal(mesh, tri, k):
    if tri.use_smooth:
        if hasattr(mesh, "corner_normals"):
            value = mesh.corner_normals[tri.loops[k]]
            return convert_normal(getattr(value, "vector", value))
        return convert_normal(mesh.loops[tri.loops[k]].normal)
    return convert_normal(tri.normal)


# blender uv to console uv, 256 = one texel, v flipped
def convert_uv(uv):
    u = round(uv.x * TEXTURE_WIDTH * 256)
    v = round((1 - uv.y) * TEXTURE_HEIGHT * 256)
    return (u, v)







# keeping uv small
# the gpu loses accuracy on big uv, the picture tiles so whole tiles can come off
# two tiles at a time keeps mirrored textures right too
def near_zero(corners):
    sizes = (TEXTURE_WIDTH * 256, TEXTURE_HEIGHT * 256)
    moved = []
    for axis in (0, 1):
        period = 2 * sizes[axis]
        low = min(uv[axis] for position, normal, uv in corners)
        moved.append((low // period) * period)
    return [(position, normal, (uv[0] - moved[0], uv[1] - moved[1])) for position, normal, uv in corners]


# a triangle this many texels across still tears, it has to be cut up in blender
WIDE_TEXELS = 1024


def is_wide(corners):
    for axis in (0, 1):
        values = [uv[axis] for position, normal, uv in corners]
        if max(values) - min(values) > WIDE_TEXELS * 256:
            return True
    return False


def warn_wide(triangles):
    count = sum(1 for corners in triangles if is_wide(corners))
    if count:
        print("export: warning, %d triangles span over %d texels and may tear, cut them into smaller ones" % (count, WIDE_TEXELS))


# reading the triangles
# every triangle as 3 corners in the order a c b
# each corner is position normal uv
def read_triangles(mesh):
    uv_layer = mesh.uv_layers.active
    triangles = []
    for tri in mesh.loop_triangles:
        corners = []
        for k in (0, 2, 1):
            normal = corner_normal(mesh, tri, k)
            position = convert_position(mesh.vertices[tri.vertices[k]].co)
            uv = (0, 0)
            if uv_layer is not None:
                uv = convert_uv(uv_layer.data[tri.loops[k]].uv)
            corners.append((position, normal, uv))
        triangles.append(near_zero(corners))
    warn_wide(triangles)
    return triangles







# sorting the triangles
# neighbors in the model become neighbors in the file so the gpu reads them in runs
GRID_STEPS = 1024
GRID_BITS = 10


# the middle of a triangle
def triangle_center(corners):
    total_x = 0
    total_y = 0
    total_z = 0
    for position, normal, uv in corners:
        total_x = total_x + position[0]
        total_y = total_y + position[1]
        total_z = total_z + position[2]
    return (total_x / 3, total_y / 3, total_z / 3)


# the smallest and largest x y z of all centers
def find_box(centers):
    low = [min(center[axis] for center in centers) for axis in range(3)]
    high = [max(center[axis] for center in centers) for axis in range(3)]
    return low, high


# where a value sits inside the box, 0 to 1023
def grid_spot(value, low, high):
    if high == low:
        return 0
    return int((value - low) / (high - low) * (GRID_STEPS - 1))


# weave the bits of the 3 spots into one number, top bits first
def z_order_number(spot_x, spot_y, spot_z):
    number = 0
    for bit in range(GRID_BITS - 1, -1, -1):
        number = number * 2 + ((spot_z >> bit) & 1)
        number = number * 2 + ((spot_y >> bit) & 1)
        number = number * 2 + ((spot_x >> bit) & 1)
    return number


# the triangles in z order
def sort_triangles(triangles):
    if len(triangles) < 2:
        return triangles
    centers = [triangle_center(corners) for corners in triangles]
    low, high = find_box(centers)
    numbers = []
    for center in centers:
        spot_x = grid_spot(center[0], low[0], high[0])
        spot_y = grid_spot(center[1], low[1], high[1])
        spot_z = grid_spot(center[2], low[2], high[2])
        numbers.append(z_order_number(spot_x, spot_y, spot_z))
    order = sorted(range(len(triangles)), key=lambda k: numbers[k])
    return [triangles[k] for k in order]











# packing records
# a normal as its 10 bits
def normal_field(n):
    return n & 0x3FF


# one 64 byte TRIANGLE record (like the command)
# blend 0 solid, 1 see through, 2 add, 3 darken, alpha 255 = solid color
# rgb is the 24 bit color of all three corners, white unless the material has a color
def pack_triangle(corners, has_uv, blend=0, alpha=255, rgb=WHITE & 0xFFFFFF, hide_back=False):
    words = []
    # words 0 to 8: the corners
    for position, normal, uv in corners:
        words.extend(position)
    # words 9 to 11: the colors
    color = (alpha << 24) | rgb
    words.extend([color, color, color])
    # the 9 normals as 10 bit fields
    n = []
    for position, normal, uv in corners:
        n.extend(normal_field(value) for value in normal)
    switches = SOLID | LIT
    if hide_back:
        switches |= HIDE_BACK
    # see through triangles do not hide what is behind them
    if blend != 0:
        switches = switches & ~DEPTH_WRITE
    if has_uv:
        switches = switches | HAS_UV
    # words 12 to 15: switches normals blend kind
    words.append(switches | (n[0] << 8) | (n[1] << 18) | (n[2] << 28))
    words.append((n[2] >> 4) | (n[3] << 6) | (n[4] << 16) | (n[5] << 26))
    words.append((n[5] >> 6) | (n[6] << 4) | (n[7] << 14) | (n[8] << 24))
    words.append((n[8] >> 8) | (blend << 2) | (KIND_TRIANGLE << 28))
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
# the 32 byte RTRR header
def make_header(data_bytes, triangle_count, record_count, has_uv):
    flags = 1 if has_uv else 0
    return b"RTRR" + struct.pack("<7I", 1, data_bytes, triangle_count, record_count, flags, 0, 0)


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
    triangles = sort_triangles(read_triangles(mesh))
    records = []
    for corners in triangles:
        records.append(pack_triangle(corners, has_uv))
        if has_uv:
            records.append(pack_uv(corners))
    data_bytes = len(records) * 64
    header = make_header(data_bytes, len(triangles), len(records), has_uv)
    write_file(OUT_PATH, header, records)
    print("export: %d triangles, %d records, %d bytes" % (len(triangles), len(records), 32 + data_bytes))


if __name__ == "__main__":
    main() # python bro