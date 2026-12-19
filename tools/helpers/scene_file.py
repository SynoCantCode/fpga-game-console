# scene_file.py: writes and reads a scene file .SCN
# layout in tools/README.md
import struct

TAG = b"RSCN"
VERSION = 4
HEADER_BYTES = 64
# a thing's own name
NAME_BYTES = 12
# a model's file, a path inside the game's folder like MODELS/LEVEL1/ROCK.MLP (version 3 had 12 bytes)
MODEL_NAME_BYTES = 48
MOST_MODELS = 32
TABLE_BYTES = MOST_MODELS * MODEL_NAME_BYTES
RECORD_BYTES = 128
MOST_RECORDS = 255

SHAPE_BALL = 0
SHAPE_BOX = 1
SHAPE_CYLINDER = 2
SHAPE_NONE = 3
# the model's own triangles (its roughest level) are the hitbox, for scenery that never moves: hills, rocks, ramps, the floor
SHAPE_MESH = 4

WORLD_FLOOR = 1
WORLD_ROOM = 2

FLAG_STATIC = 1
FLAG_ASLEEP = 2
FLAG_SKY = 4
FLAG_NO_CULL = 8
FLAG_OWN_GRAVITY = 16
FLAG_HIDDEN = 32
FLAG_CHEAP = 128


# a world with nothing set: no floor and no room
def new_world():
    return {
        "gravity": 0.0,
        "floor": None,
        "room": None,
        "background": 0,
    }


# a record with every number at its default: no hitbox, no feel, it moves
def new_record(model, name=""):
    return {
        "model": model,
        "name": name,
        "x": 0.0, "y": 0.0, "z": 0.0,
        "yaw": 0.0, "pitch": 0.0, "roll": 0.0,
        "wide": 1.0, "tall": 1.0, "deep": 1.0,
        "shape": SHAPE_NONE,
        "size_a": 0.0, "size_b": 0.0, "size_c": 0.0,
        "bounce": 0.0, "grip": 0.0, "friction": 0.0, "mass": 0.0, "settle": 0.0,
        "gravity": 0.0,
        "flags": 0,
    }


# a name as size bytes: plain ASCII, padded with zeros, it has to be short enough to leave one zero
def name_bytes(text, size=NAME_BYTES):
    data = text.encode("ascii")
    if len(data) >= size:
        raise ValueError("name too long (%d letters at most): %s" % (size - 1, text))
    return data + b"\x00" * (size - len(data))


# the text of a 12 byte name
def name_text(data):
    return data.split(b"\x00")[0].decode("ascii")


# the model files the records use, each once, in the order they first appear
def models_of(records):
    models = []
    for record in records:
        if record["model"] not in models:
            models.append(record["model"])
    return models


# one record as 128 bytes, model_number is where its model is in the table
def pack_record(record, model_number):
    data = struct.pack("<I", model_number) + name_bytes(record["name"])
    data += struct.pack("<9f", record["x"], record["y"], record["z"], record["yaw"], record["pitch"], record["roll"], record["wide"], record["tall"], record["deep"])
    data += struct.pack("<I3f", record["shape"], record["size_a"], record["size_b"], record["size_c"])
    data += struct.pack("<5f", record["bounce"], record["grip"], record["friction"], record["mass"], record["settle"])
    data += struct.pack("<fI", record["gravity"], record["flags"])
    return data + b"\x00" * (RECORD_BYTES - len(data))


# one record from 128 bytes, the model name is looked up in the table
def unpack_record(data, models):
    (model_number,) = struct.unpack("<I", data[0:4])
    record = new_record(models[model_number], name_text(data[4:16]))
    (record["x"], record["y"], record["z"], record["yaw"], record["pitch"], record["roll"],
     record["wide"], record["tall"], record["deep"]) = struct.unpack("<9f", data[16:52])
    (record["shape"], record["size_a"], record["size_b"], record["size_c"]) = struct.unpack("<I3f", data[52:68])
    (record["bounce"], record["grip"], record["friction"], record["mass"], record["settle"]) = struct.unpack("<5f", data[68:88])
    (record["gravity"], record["flags"]) = struct.unpack("<fI", data[88:96])
    return record


# the header as 64 bytes
def pack_header(world, count, model_count):
    flags = 0
    floor = 0.0
    room = (0.0,) * 6
    if world["floor"] is not None:
        flags |= WORLD_FLOOR
        floor = world["floor"]
    if world["room"] is not None:
        flags |= WORLD_ROOM
        room = tuple(world["room"])
    after = 32 + TABLE_BYTES + count * RECORD_BYTES
    head = TAG + struct.pack("<3I", VERSION, after, count)
    head += struct.pack("<fIf6fIII", world["gravity"], flags, floor, *room, world["background"], model_count, 0)
    return head


# the whole scene file as bytes
def pack(world, records):
    if len(records) > MOST_RECORDS:
        raise ValueError("a scene holds %d things at most" % MOST_RECORDS)
    models = models_of(records)
    if len(models) > MOST_MODELS:
        raise ValueError("a scene uses %d models at most" % MOST_MODELS)
    data = pack_header(world, len(records), len(models))
    table = b"".join(name_bytes(name, MODEL_NAME_BYTES) for name in models)
    data += table + b"\x00" * (TABLE_BYTES - len(table))
    for record in records:
        data += pack_record(record, models.index(record["model"]))
    return data


# the world and the records from a scene file's bytes
def unpack(data):
    if len(data) < HEADER_BYTES or data[:4] != TAG:
        raise ValueError("not a scene file")
    version, after, count = struct.unpack("<3I", data[4:16])
    if version != VERSION:
        raise ValueError("scene file version %d is not known" % version)
    if len(data) < HEADER_BYTES + TABLE_BYTES + count * RECORD_BYTES:
        raise ValueError("scene file is cut short")
    gravity, flags, floor = struct.unpack("<fIf", data[16:28])
    room = struct.unpack("<6f", data[28:52])
    background, model_count = struct.unpack("<II", data[52:60])
    world = new_world()
    world["gravity"] = gravity
    world["background"] = background
    if flags & WORLD_FLOOR:
        world["floor"] = floor
    if flags & WORLD_ROOM:
        world["room"] = room
    models = [name_text(data[HEADER_BYTES + i * MODEL_NAME_BYTES:HEADER_BYTES + (i + 1) * MODEL_NAME_BYTES]) for i in range(model_count)]
    records = []
    for i in range(count):
        start = HEADER_BYTES + TABLE_BYTES + i * RECORD_BYTES
        records.append(unpack_record(data[start:start + RECORD_BYTES], models))
    return world, records
