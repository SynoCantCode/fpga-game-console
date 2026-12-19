# Tools

PC scripts for making things for the console and getting them onto it.

Install what they need with `pip install -r requirements.txt` (pillow, numpy, pyserial).
The model exporter runs inside Blender.

The scripts in this folder are the ones you run. `helpers/` holds the ones only other scripts call:
`pc_link.py` (the serial link every upload tool shares), `texture_layout.py` (where each mip level sits),
`blend_to_trr.py` (a model's bare shape), `blend_to_lods.py` (the detail levels), `scene_file.py` and
`scene_convert.py` (the .SCN bytes and one record per object). You can still run `blend_to_trr.py` and
`blend_to_lods.py` by hand from there.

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
then every mip level. The layout math is in helpers/texture_layout.py, a copy of the one the GPU's
tests use in hardware/gpu/test/texture.

In a game: `gpu.load_texture(slot, "NAME.TTX", where, room, switches)`

## blend_to_trr.py

Exports the active Blender object as a .TRR model.

```
blender --background MODEL.blend --python helpers/blend_to_trr.py -- OUT.TRR
```

Blender's Z up becomes the console's Y up, positions are multiplied by 65536,
normals by 512, and uv is counted in texels. The triangles are sorted so the ones
next to each other in the model are next to each other in the file, which makes
the GPU faster.

The file is a 32 byte header (RTRR, version, data bytes, triangles, records, has uv)
then one 64 byte TRIANGLE record per triangle, plus a UV record after each one if the
mesh has uv.

In a game: `gpu.load_model("NAME.TRR", where, room, first_slot, &model)` then `gpu.send_model(&model)`

Smooth-shaded faces get each corner's own normal and flat-shaded faces keep their face normal. A bare .TRR is always white; for colors use blend_to_mdl.py.

## blend_to_mdl.py

Exports the active Blender object as a .MDL: the shape with its textures and shine.

```
blender MODEL.blend --background --python blend_to_mdl.py -- OUT.MDL
```

Each material becomes a part. A picture plugged into the material becomes a .TTX inside the file
(its width and height must be powers of two from 8 to 1024, and a picture with a custom property
blocky = 1 is stored blocky). A material's custom properties shine and reflect (0 to 3) become a
.MAT. It needs normal Python with pillow and numpy on the PATH to make the textures.
A material without a picture gives its triangles its base color (Principled Base Color, else the viewport color); a material with a picture stays white. Smooth-shaded faces get per-corner normals, flat faces keep the face normal. For see through parts give the material blend = 1
(see through), 2 (add) or 3 (darken) and optionally alpha from 0 to 1; they are written after the solid parts.
**Easiest: the Blender buttons.** The add-on `tools/blender_addon/addons/turbine_console/` (one file for each job: `settings.py`, `models_panel.py`, `materials_panel.py`, and later `scenes`) adds a **Turbine** tab in the 3D View sidebar (press N) with an **Export for console** button, and a **Console look** panel in the Material tab. Install: Blender, Edit > Preferences > File Paths > Script Directories > add the folder `tools/blender_addon`, restart Blender, then Edit > Preferences > Add-ons and tick "Turbine console export". Keep the add-on where it is in the repo, it uses the scripts in `tools/`. In the Material tab, press "Add console look" and you get shine (0 to 3), reflect (0 to 3), blend, alpha and hide back as boxes. Without the add-on you make the same material custom properties by hand: Properties editor > Material tab > scroll down to Custom Properties > the + button > name `shine`, type Integer, value 0 to 3 (the same for `reflect`, `blend`, `hide_back`, and `alpha` as a Float).

**One command, no buttons:** `blender FILE.blend --background --python tools/export_for_console.py -- OUTFOLDER [--name SHIP] [--ratios 1,0.5,0.25] [--borders 8,20] [--margin 1.0] [--loose]` writes `OUTFOLDER/NAME.MLP` from the active object, named after the object in capitals (7 letters or fewer) unless you give `--name`. Only the pack is kept unless you ask for `--loose`. The game loads it with `chip.load_file("NAME.MLP", where, room)`. `hide_back` is on for every material unless it says `hide_back = 0` (a flat open surface seen from both sides needs 0).

The pieces underneath: `blend_to_lods.py` makes the levels. Detail levels: `blender FILE.blend --background --python tools/helpers/blend_to_lods.py -- OUT/NAME [--ratios 1,0.5,0.25] [--trr]` writes NAME.MDL, NAME1.MDL, NAME2.MDL from the active object (the name is 7 letters or fewer). Level 0 is the object as it is. A level above 0 is a hand made object named like the active one plus _LOD1 or _LOD2 if it exists, otherwise a Decimate (collapse) copy at that share of the triangles. Decimate can leave shading and UV artifacts on textured models (the chip pack needed hand made levels), so check each level and replace any bad one by hand. With --trr it writes bare NAME.TRR, NAME1.TRR, NAME2.TRR instead. Textures have no levels to make: the GPU already picks a smaller mipmap for a texture that is far away. In a game, `gpu.load_model("NAME.MDL", ...)` (or `NAME.TRR`) loads the model and finds NAME1 and NAME2 next to it by itself if they exist. Every Thing that uses that model then draws the level that fits its distance, with nothing to set. Leave 3 times `room` for such a model. The level files are plain models, with no distances in them. With `--pack` it also writes `NAME.MLP`, a model pack that holds all the levels in one file; `--borders 8,20` is where level 1 and level 2 take over (in the model's own radii) and `--margin 1.0` is how far past a border the distance goes before the level changes. Both go in the pack header, and a number you do not give is written as 0, which means the game's defaults apply (`gpu.set_level_defaults`, 8 and 20 radii and margin 1 if the game never sets them). A number in the pack wins over the game's defaults. Loose files always use the game's defaults. To pack files you already have: `python tools/make_mlp.py OUT.MLP LEVEL0.MDL LEVEL1.MDL LEVEL2.MDL [--borders 8,20] [--margin 1.0]`. A pack is a 64 byte header (tag RMLP, version, bytes after the first 32, file count, margin, level 1 distance and level 2 distance, all in hundredths) and then whole, untouched .MDL or .TRR files, each on a 64 byte boundary. `gpu.load_model("NAME.MLP", ...)` reads it in one go; give it `room` for the whole pack plus the command lists, not 3 times. The VS Code viewer opens `.MLP` files too, with a box to pick the detail level. Test: `python dev/tests/tools/test_lods.py`, `python dev/tests/tools/test_blender_addon.py` and `node language/vscode/test_pack_reader.js`.

The GPU skips the back faces of every material (HIDE_BACK) unless the material has a custom property hide_back = 0. A closed object, like a chip or a ball, wants it on. A flat open surface seen from both sides, like a leaf or a flag, needs hide_back = 0 or it vanishes from behind.

In a game: `gpu.load_model("NAME.MDL", where, room, first_slot, &model)` then `gpu.send_model(&model)`.
A .TRR is the bare shape instead, and takes whatever texture and shine the game has on.

## Making a game

```
python new_game.py NAME "Title"        make programs/games/NAME/ with src/, art/ and card/
python sync_game.py NAME [--run]       build src/main.riv into card/GAME.BIN, send what changed in card/
```

`card/` is the game's folder on the console, file for file: MODELS/, TEXTURES/, SOUNDS/, SCENES/, FONTS/ and any
subfolders in them. More in programs/games/README.md.

## Scenes from Blender (blend_to_scn.py, the Turbine panel)

```
blender FILE.blend --background --python blend_to_scn.py -- OUTFOLDER/NAME [--no-models]
```

Every mesh object becomes one thing in NAME.SCN, and every different model is written once (.MLP with detail levels,
or .MDL). Objects that share a mesh share the model. Objects named like _LOD1 / _LOD2 are detail levels of another
object and are left out, and so is one with console_skip on. Exporting into a game's card/ folder (it has INFO.TXT)
puts the scene in SCENES/ and the models in MODELS/.

Blender has z up and the console has y up, so y and z swap. An object's settings are custom properties, all optional:

| Property | What it does |
|---|---|
| console_model | the model file name; left out it comes from the mesh's name |
| console_lod | false makes a plain .MDL with no detail levels |
| console_name | the thing's name for scene.find, 11 letters or fewer; left out it is the object's name |
| console_physics | true makes it fall and hit; left out it is scenery that never moves |
| console_shape | ball, box, cylinder, mesh or none; the size is the object's size. mesh uses the model's own triangles and never moves |
| console_bounce, _grip, _friction, _mass, _settle | how it feels; left out the game's defaults apply |
| console_gravity | its own gravity |
| console_detail | full or cheap (the flat stacking shortcut for chips) |
| console_asleep, _sky, _no_cull, _hidden | true or false |

The scene's own properties set the world: console_gravity, console_floor, console_room_low and console_room_high
(three numbers each), console_background (like FF1C2230).

A .SCN file is a 64 byte header, a table of 32 model paths of 48 bytes, then 128 bytes for each thing.
All numbers are little endian, floats are 32 bit.

| Header word | What |
|---|---|
| 0 | tag RSCN |
| 1 | version 4 |
| 2 | bytes after the first 32 |
| 3 | how many things |
| 4 | gravity |
| 5 | flags: bit 0 floor on, bit 1 room on |
| 6 | floor height |
| 7 to 12 | the room: low x, high x, low y, high y, low z, high z |
| 13 | background color 0xAARRGGBB, 0 keeps the game's own |
| 14 | how many models |

| Thing bytes | What |
|---|---|
| 0 | the model's number in the table |
| 4 to 15 | the thing's name |
| 16 to 51 | x y z, yaw pitch roll, wide tall deep |
| 52 | hitbox shape: 0 ball, 1 box, 2 cylinder, 3 none, 4 mesh |
| 56 to 67 | the hitbox's three sizes |
| 68 to 87 | bounce grip friction mass settle (0.0 is the game's own) |
| 88 | its own gravity |
| 92 | flags: 1 static, 2 asleep, 4 sky, 8 never culled, 16 own gravity, 32 hidden, 128 cheap |

## Sounds (make_snd.py)

```
python make_snd.py IN.WAV OUT.STE [--gain 0.8] [--mono]
python make_snd.py --tone 440 0.5 OUT.MON [--nofade]
python make_snd.py --click OUT.MON
python make_snd.py --stereo-tones 440 660 3 OUT.STE
```

A stereo WAV makes a .STE and --mono mixes it into a .MON half the size. The tool fixes the ending itself.
--nofade keeps a looping tone's ends unfaded. A sound file is a 32 byte header (RSND, version 1, sample bytes,
sample count, rate, channels, bits per sample, 0) and then 16 bit samples at 48,000 a second; a stereo file has
a left and a right sample for each.

## Kernels and screenshots

```
python send_kernel.py [KERNEL.BIN]          put a new kernel on the os card, the old one is kept as KERNEL.Vn
python screenshot.py LOG OUTFOLDER [NAME]   PNGs from what os.screenshot sent over the serial line
```

## Sending things to the console

The console only listens when it's at home with no game running.
All three use COM11.

```
python test_game.py GAME.bin [FILE ...]          run a game without saving it, files go to TESTRUN first
python send_file.py MYGAME GAME.BIN ROCK.TRR     put files in GAMES/MYGAME on the card
python send_file.py MYGAME ROCK.MDL --into MODELS   put files in a subfolder (made if new)
python run_game.py MYGAME                        start GAMES/MYGAME/GAME.BIN
python delete_file.py MYGAME ROCK.TRR            delete files from GAMES/MYGAME (a path works: MODELS/ROCK.MDL)
python delete_file.py MYGAME                     delete the folder, it has to be empty
```

helpers/pc_link.py is the shared part. Each one knocks first (RVGM test, RVFL file, RVRN run, RVDL delete),
waits for UPLOAD READY, then sends a short header and the data with a checksum.
The header goes at 115,200 baud. For the data both sides switch to 2,000,000 and back after,
so 120 KB takes about a second and 2 MB about 15.
A file only goes on the card if the checksum matches.

## Looking at the files

The Rivet VS Code extension in language/vscode opens .TTX textures and .TRR models.
