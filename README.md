# FPGA Game Console

A 32-bit 3D game console built on an FPGA. The GPU, display output and memory system are written in Verilog. It runs on a real board and draws to a TV over HDMI.

![The whole GPU, cell by cell](docs/images/gpu-cells.jpg)

*The whole GPU as 115,909 cells, generated from the Verilog: the back half (tiles, raster, textures, blend, write-out) on the left, projection on the right.*

This repo only shows the hardware side and it is still in progress. The console's software is written in Rivet, its own programming language: see [Rivet_Language](https://github.com/SynoCantCode/Rivet_Language).

## Progress reports

- [Progress Report 1, early December 2026](docs/progress/progress-report-1.pdf) (PDF): what was built from 6 November to 2 December, how it is checked, the language and the controllers, and what's next
- [Progress Report 2, 11 December 2026](docs/progress/progress-report-2.pdf) (PDF): 3 to 11 December: known good builds 14 to 18, the kernel and SD card, the wireless controllers, the GPU driver and the first games in Rivet (18,432 triangles at 60 fps), what really limits the triangle count, and two bugs found on the TV

## Hardware manual

- [Console Hardware Architecture](docs/hardware/hardware-architecture.pdf) (PDF): how every part of the hardware works, module by module, from the Verilog itself
- [GPU poster, cell by cell](docs/hardware/gpu-poster-cells.pdf) (PDF): the whole GPU as 115,909 cells and 285,126 connections, generated from the Verilog. Zoom in
- [GPU poster, module by module](docs/hardware/gpu-poster-modules.pdf) (PDF): all 134 module instances and 1,658 named wires
- [Build History](docs/hardware/build-history.pdf) (PDF): every known-good build, 1 to 29: what each added, its timing, the board results and the power cycles, with the triangles a frame at 60 fps over time
- [Console Wiring Guide](docs/hardware/wiring-guide.pdf) (PDF): how the SD card, the clock, the front-panel chip and the wireless chip connect to the board, wire by wire, with the board test results (the controllers themselves are in the Controllers Manual)
- [3D Model Format](docs/models/model-format.pdf) (PDF): the path of a triangle from Blender to the GPU: the exporter's conversion rules, the .TRR and .MDL files and the 64-byte records bit by bit, what is in a record and what is a command, and the VS Code model viewer

## Controllers manual

- [Controllers Manual](docs/controllers/controllers-manual.pdf) (PDF): the wireless controllers end to end: parts, wiring, the radio protocol, the link to the board with its measured results, memory maps, the firmware and how each controller is set up

## Board

Sipeed Tang Mega 138K Dock

- FPGA: Gowin GW5AST-138
- CPU: Andes A25 RISC-V, built into the chip
- Memory: 1 GB DDR3
- Video: HDMI, 1280 x 720 at 60 Hz

## How it works

1. The CPU writes a list of drawing commands into memory and tells the GPU to start
2. The GPU reads the list and draws the frame into a frame buffer in DDR3
3. The display reads the finished frame and sends it to the TV

The CPU, GPU and display share the DDR3 through one arbiter.

## GPU

The GPU is tile based and split in two halves.

- Front half: reads the commands, projects and lights each corner, sets up each triangle and sorts the triangles into screen tiles
- Back half: draws one tile at a time with a depth test and writes it to the frame buffer

## What it has right now

- depth buffering
- 2x anti-aliasing
- smooth shading
- lighting (2 suns and 2 lamps) with shine highlights
- fog
- textures: perspective-correct, up to 1024 x 1024, mipmaps, 16-bit formats, a 32 KB texture cache
- reflections of the surroundings (a sphere map) on rounded things
- clipping (triangles that cross the edge of the view are cut, not dropped)
- transparency (normal and additive)
- 92,160 plain triangles a frame at 60 fps, all on screen, and 56,000 with textures, lighting, shine and fog on (measured on the board, KG29)
- an SD card reader with an interrupt and a double buffer, so games load in the background

![Transparency: glass, water and a fading pane](docs/images/transparency.png)

*Transparency preview from the GPU's model while it was being planned: glass at 40%, water, and a pane fading from 100% to 0%. Solid things are drawn first, then the see-through ones from far to near.*

## Folders

- hardware/gpu
- hardware/display
- hardware/memory
- hardware/cpu
- hardware/io
- hardware/debug

Each one has a test folder with test benches. The [tools](tools/) folder has the PC-side tools: pictures to textures, Blender models to the GPU's triangle records, and sending games to the board (see its README). The controllers folder has the wireless controllers' firmware (the controller and the console's own C6) and flash.sh, which sets each controller up (build with PlatformIO: `pio run` in either folder).

## Notes

AI Aided Project

Gowin's own files (the CPU, the DDR3 controller and the PLLs) are not included so it will not build straight from this repo.
