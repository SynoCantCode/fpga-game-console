# Tools

PC scripts for making things for the console and getting them onto it.

Install what they need with `pip install -r requirements.txt` (pillow, numpy, pyserial).
The model exporter runs inside Blender.

## make_texture.py

Turns a picture into a .TTX texture.

```
python make_texture.py PICTURE OUT.TTX [--format 565|1555|4444] [--size WxH] [--dither] [--blocky] [--preview CHECK.png]
```

Width and height have to be powers of two from 8 to 1024. Use --size to resize first.
If you leave out --format it picks one from the picture's alpha:
565 for solid pictures, 1555 for cut-outs, 4444 for see-through.
A texture looks smooth up close unless you give --blocky, which is saved in the file.
--dither hides color banding. --preview saves a PNG of what the GPU will show.

The file is a 32 byte header (RTEX, version, data bytes, log2 width, log2 height, format)
then every mip level. The layout math is in texture_layout.py, a copy of the one the GPU's
tests use in hardware/gpu/test/texture.

In a game: `gpu.load_texture(slot, "NAME.TTX", where, room, switches)`

## blend_to_trr.py

Exports the active Blender object as a .TRR model.

```
blender --background MODEL.blend --python blend_to_trr.py -- OUT.TRR
```

Blender's Z up becomes the console's Y up, positions are multiplied by 65536,
normals by 512, and uv is counted in texels. The triangles are sorted so the ones
next to each other in the model are next to each other in the file, which makes
the GPU faster.

The file is a 32 byte header (RTRR, version, data bytes, triangles, records, has uv)
then one 64 byte TRIANGLE record per triangle, plus a UV record after each one if the
mesh has uv.

In a game: `gpu.load_model("NAME.TRR", where, room, first_slot, &model)` then `gpu.draw_model(&model)`

## blend_to_mdl.py

Exports the active Blender object as a .MDL: the shape with its textures and shine.

```
blender MODEL.blend --background --python blend_to_mdl.py -- OUT.MDL
```

Each material becomes a part. A picture plugged into the material becomes a .TTX inside the file
(its width and height must be powers of two from 8 to 1024, and a picture with a custom property
blocky = 1 is stored blocky). A material's custom properties shine and reflect (0 to 3) become a
.MAT. It needs normal Python with pillow and numpy on the PATH to make the textures.
Materials without a picture come out white. For see through parts give the material blend = 1
(see through), 2 (add) or 3 (darken) and optionally alpha from 0 to 1; they are written after the solid parts.

In a game: `gpu.load_model("NAME.MDL", where, room, first_slot, &model)` then `gpu.draw_model(&model)`.
A .TRR is the bare shape instead, and takes whatever texture and shine the game has on.

## Sending things to the console

The console only listens when it's at home with no game running.
All three use COM11.

```
python test_game.py GAME.bin [FILE ...]          run a game without saving it, files go to TESTRUN first
python send_file.py MYGAME GAME.BIN ROCK.TRR     put files in GAMES/MYGAME on the card
python run_game.py MYGAME                        start GAMES/MYGAME/GAME.BIN
python delete_file.py MYGAME ROCK.TRR            delete files from GAMES/MYGAME
python delete_file.py MYGAME                     delete the folder, it has to be empty
```

pc_link.py is the shared part. Each one knocks first (RVGM test, RVFL file, RVRN run, RVDL delete),
waits for UPLOAD READY, then sends a short header and the data with a checksum.
The header goes at 115,200 baud. For the data both sides switch to 2,000,000 and back after,
so 120 KB takes about a second and 2 MB about 15.
A file only goes on the card if the checksum matches.

## Looking at the files

The Rivet VS Code extension in language/vscode opens .TTX textures and .TRR models.
