# Tools

PC-side tools for making content for the console and getting it onto the board.

| Tool | Does |
|---|---|
| `make_texture.py` | picture → `.RTX` texture file in the GPU's memory layout |
| `export_model.py` | Blender object → `.MDL` model file of GPU triangle records |
| `send_game.py` | sends a built game to the board over the USB serial line, to run or to install |

Needs Python 3 with `pillow`, `numpy` (textures) and `pyserial` (uploads): `pip install -r requirements.txt`. The model exporter runs inside Blender.

## make_texture.py

```
python make_texture.py PICTURE OUT.RTX [--format 565|1555|4444] [--size WxH] [--dither] [--preview CHECK.png]
```

- The picture's width and height must each be a power of two from 8 to 1024, or use `--size` to resize it first.
- The format is picked from the picture's alpha unless `--format` is given:

| Format | Texel (16 bits) | For |
|---|---|---|
| 565 | 5 red, 6 green, 5 blue | solid pictures |
| 1555 | 1 alpha bit + 5 / 5 / 5 | cut-outs (alpha only 0 or 255) |
| 4444 | 4 alpha + 4 / 4 / 4 | see-through (any other alpha) |

- `--dither` mixes neighboring colors in a fixed 4 × 4 pattern so slow gradients don't show bands.
- `--preview` writes a PNG of exactly what the GPU will show.

**The file:** a 32-byte header (`RTEX`, version, data bytes, log2 width, log2 height, format, 0, 0), then every mip level down to 1 × 1. Texels are stored in 4 × 4 squares (one 32-byte memory read each), squares in 8 × 8 groups (32 × 32 texels), groups row by row. The layout math is in `texture_layout.py`, a copy of the file the GPU's own tests check the hardware against (`hardware/gpu/test/texture/texture_layout.py`); if the layout ever changes, copy it again.

On the console: `gpu.load_texture(slot, "NAME.RTX", where, room, switches)` loads the file from the game's folder and sets the texture slot from the header.

## export_model.py

Run it with Blender, without a window:

```
blender --background MODEL.blend --python export_model.py -- OUT.MDL
```

It exports the active object of the `.blend` file. Leave out `MODEL.blend` and use `--factory-startup` to export Blender's default cube.

**The conversion:**

| Blender | Console |
|---|---|
| faces of any shape | triangles (`mesh.loop_triangles`) |
| x, y, z with Z up | (x, z, y) with Y up, then × 65536 (Q16.16) |
| front = corners counter-clockwise | the corners written A, C, B (the GPU's front is clockwise on screen) |
| face normal | swapped the same way, × 512, kept within −512 … 511 (10 bits) |
| uv, v = 0 at the bottom | u × width × 256, (1 − v) × height × 256 (the texture's row 0 is the top) |

**The file:** a 32-byte header (`RMDL`, version, data bytes, triangle count, record count, flags: bit 0 = has uv, 0, 0), then one 64-byte TRIANGLE record per triangle, each followed by a 64-byte UV record when the mesh has uv. The records are exactly what the GPU reads.

## send_game.py

```
python send_game.py GAME.bin [--install NAME] [PORT] [SECONDS]
```

- Without `--install`, the game runs from memory and a restart brings back the game on the card.
- With `--install NAME` it is also written to the game card as `GAMES/NAME/GAME.BIN`.
- `PORT` defaults to `COM11`. `SECONDS` is how long to show the board's output afterwards (default 20).

The kernel watches the serial line for a knock (`RVGM` = run, `RVIN` + a folder name = install), ends the running game, answers `UPLOAD READY`, then takes the length, the bytes and a checksum.

## Viewing the files

The Rivet VS Code extension (`language/vscode`) opens `.RTX` files as pictures (every mip level) and `.MDL` files in 3D, with each triangle's record decoded.
