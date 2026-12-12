# Tile painter (#150)

The editor GUI (README "Editor GUI") paints one tile map per scene. The toolbar's Tiles button puts the map canvas in
place of the 3D viewport and the tile tools in place of the inspector; 3D switches back. `?scene=tiles` opens the
editor with an empty 20 x 12 map and the painter open.

![The tile painter in Chrome after `editor-web-check`: a brick stroke on row 0 and a grass stroke on row 5](images/tile-painter.png)

| Part | Where |
|---|---|
| The map, its rows, the built-in tile set | `editor/tiles.mojo` (`TileDoc`, `builtin_tileset`, `builtin_atlas`) |
| Commands | `editor/builtin_tiles.mojo` |
| Panels | `editor/builtin_tile_panels.mojo` (`TileCanvas`, `TileTools`) |
| The runtime's map, autotiling, collision, the `.ltilemap` file | `game/tilemap.mojo` (`TileMap`, `autotile`, `solid_rects`, `parse_ltilemap`, `ltilemap_bytes`), [2d.md](2d.md) "Tilemaps" |
| Tiles drawn in the HUD | `GameMode.hud_images`: an atlas whose frame i is `Ui.image` id i, uploaded once by the shell |

## Tools

- **Paint**: press and drag over cells to put the picked palette tile on them. A cell painted with a tile loses its
  terrain.
- **Erase**: the same stroke empties the cells.
- **Fill**: a click fills the region of cells joined by their sides that hold the same tile and no terrain.
- **Terrain** (Grass, Water): the stroke gives cells a terrain, and every terrain cell gets the tile of its terrain
  whose mask matches the sides where the same terrain continues (`autotile`, 4 neighbours: N = 1, E = 2, S = 4,
  W = 8). The map's edge counts as the same terrain, so a filled border has no seam.
- **Collision**: draws each tile's collision rectangles over the map.
- **Shape**: Full, Top (the top half) or None for the picked tile's collision.
- **New 20 x 12 map** replaces the map (Undo brings the old one back).

A stroke is one undo step and one journal line. While the pointer is down, the canvas queues one line a frame that
names every cell the stroke has crossed so far, all under one drag key:

```
tile_paint 1 0 0 1 0 2 0 3 0 4 0
```

Painting a cell a second time gives the same result as painting it once. Because of that, the undo history keeps one
step, and the journal keeps the stroke's last line, which paints the same cells in the same order when it is replayed
from before the stroke.

## Commands

```
tiles_new <cols> <rows>                          1..256 each side
tile_paint <tile> <c> <r> [<c> <r> ...]          tile index 0..35, or its name (brick, grass/5)
tile_erase <c> <r> [<c> <r> ...]
tile_fill <tile|-1> <c> <r>
terrain_paint <grass|water|none> <c> <r> [<c> <r> ...]
tile_shape <tile> none | <x> <y> <w> <h> ...     tile pixels, inside the 16 x 16 tile, y down
```

A bad line changes nothing. Examples of bad lines: a tile out of range, a cell outside the map, an odd count of
coordinates, an unknown terrain, a rectangle outside the tile. `ludens cmd` and `ludens script` run the same commands.

## Built-in tiles

There are 36 tiles of 16 x 16 pixels, drawn by code (`tile_pixel`), so the painter needs no image file:

| Index | Tile | Collision |
|---|---|---|
| 0 | stone | full |
| 1 | brick | full |
| 2 | plank | top half |
| 3 | spike | none |
| 4 .. 19 | `grass/<mask>`, terrain 1 | full |
| 20 .. 35 | `water/<mask>`, terrain 2 | none |

## Saved

A scene keeps the map as rows. One tile is one world unit, and the map's top-left corner is at (0, rows).

```
tiles.size = 20 12
tiles.row.0 = -1 -1 1 1 1 -1 ...        every row: -1 empty, else the tile index
tiles.terrain.5 = 0 0 1 1 1 1 1 0 ...   every row, written only when some cell has a terrain
tiles.shape.2 = none                    only for a tile whose rectangles differ from the built-in ones
tiles.shape.0 = 0 0 16 8
```

`ludens-core tilemap <scene> <out.ltilemap>` writes the map as a `.ltilemap` v1 file. That is the file
`scripts/assets/convert_tilemap.py` writes from Tiled and the file `parse_ltilemap` reads (16 tile pixels per world
unit). The file holds the 36 tile names, terrains, masks and collision rectangles, and one layer `ground` on sort
layer `world`. The frame names are the atlas frames of `builtin_atlas()`.

## Measured

`tests/editor_tiles.mojo` has 35 checks, all passing:

- The Tiles switch opens the painter, and New makes a 20 x 12 map.
- A 12-frame stroke over 5 cells is one undo step and one journal line.
- Grass along a row and down a column gives masks 15 at the crossing, 2 and 8 at the row's ends, 4 and 1 at the
  column's ends, and 10 in between.
- Fill on the empty map turns 227 cells stone (240 minus 5 bricks and 8 grass cells), and Undo takes all 227 back.
- An erase stroke empties the cells it crosses. Shape None and Shape Top change the picked tile's collision.
- The journal (10 lines) replayed through the CLI entry gives the same tile rows.
- A saved scene loads back to the same map and the same world hash.
- `ltilemap_bytes` followed by `parse_ltilemap` gives the same cells, names, shapes and origin (2287 bytes), and
  writing the result again gives the same bytes.
- `solid_rects` merges the 3 bricks into one rectangle.
- 11 bad command lines and 6 bad row sets are refused.

`tests/test_cli.py` paints through `ludens cmd` and checks the `.ltilemap` header and cells. `editor-web-check`
(Chrome, real pointer events) opens Tiles, makes a map, paints a brick stroke and a grass stroke: the page's journal
has the three lines `tiles_new 20 12`, `tile_paint 1 0 0 1 0 2 0 3 0 4 0` and
`terrain_paint grass 2 5 3 5 4 5 5 5 6 5`. The 25 `tiles.` rows the page saved are the same as the rows that
`ludens-core script` (native) wrote for the same journal, and the same as the rows of the saved file after it was
loaded natively.

## Not done yet

- Only the built-in tile set. A project's own atlas (`.latlas`) and Tiled tilesets are not offered in the palette.
- One layer per map, no flips, no 8-neighbour (blob) terrains in the palette. The runtime and the file have all three.
- A tile's collision shape is one of Full, Top or None from the GUI. Other rectangles go through `tile_shape`.
- The editor's play mode does not run the map. Use `ludens-core tilemap` and load the file in a game.
