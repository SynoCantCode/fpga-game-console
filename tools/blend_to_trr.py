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
def pack_triangle(corners, has_uv, blend=0, alpha=255):
    words = []
    # words 0 to 8: the corners
    for position, normal, uv in corners:
        words.extend(position)
    # words 9 to 11: the colors
    color = (alpha << 24) | (WHITE & 0xFFFFFF)
    words.extend([color, color, color])
    # the 9 normals as 10 bit fields
    n = []
    for position, normal, uv in corners:
        n.extend(normal_field(value) for value in normal)
    switches = SOLID | LIT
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