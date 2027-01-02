# Alembic caches in a game

`ludens import` turns an `.abc` archive (Blender, Houdini, Maya) into one file of world-space frames
(`editor/importer_simcache.mojo`). A game reads it with `read_geometry_cache` (`game/geometry_cache.mojo`, #389):

```mojo
from game.geometry_cache import read_geometry_cache
from game.camera_view import View

var cache = read_geometry_cache(bytes)
var i = cache.find("Drum")                       # the object's name, -1 when there is none
ref drum = cache.objects[i]
var f = cache.frame_at(seconds)                  # the nearest frame, clamped to the clip
ref points = drum.shape.pos[f]                   # x, y, z per vertex
var k = 0                                        # the first face corner
var v = drum.shape.indices[f][k]
var normal = drum.normals.at(f, v, k)            # per vertex or per corner: `at` takes both numbers
var uv = drum.uvs.at(f, v, k)                    # raises when the object has none: ask `drum.uvs.present()`

var pose = cache.cameras[0].pose(cache.time_to_frame(seconds), aspect)
var view = View(pose, aspect)                    # a cutscene camera, blended between frames
```

## What is kept

| In the file | In the game |
|---|---|
| Meshes, subdivision cages, points, curves | `shape`: positions, faces counter-clockwise, point ids, vertices per curve |
| `N`, `uv` of a mesh | `normals` (length 1), `uvs` (v counted down from the top, as this engine's textures and glTF) |
| `.velocities` | `velocities`, metres per second in world axes; a moving transform above the object is not added |
| The first parameter marked `interpretation=rgb` or `rgba` | `colours`, the file's own numbers. Alembic does not say whether they are linear: Blender writes float colours linear and byte colours sRGB |
| Cameras | place, rotation, focal length, film size and offsets, squeeze, f-stop, focus, clip distances, per frame |
| Cubic curves, NURBS | polylines: `curve_samples = 8` points per segment in the `.import` file (1 to 64) |

Not kept: more UV sets and colours, widths, other parameters, user properties, face sets, lights, NURBS patches, visibility
over time. `ludens preview file.abc` lists what a file has of these, and any attribute it could not read, with the reason.

An attribute that never changes is stored once. Normals per face corner are the largest part of a deformed mesh: 25,921
vertices for 24 frames are 8.0 MB without them and 38.3 MB with them (the source is 38.4 MB), and import in 0.35 s instead
of 0.11 s (native, one core of a cloud machine).

## Curves

- Bezier and Catmull-Rom curves pass through their points. A Catmull-Rom curve starts at its first vertex and ends at its
  last, as in Blender; USD and RenderMan leave out the first and the last segment.
- An open B-spline without knots starts beside its first vertex, not on it: that is the curve Alembic's basis describes, and
  what USD reads. Blender's importer pulls the ends of Alembic's cubic type to the first and last vertex. A tool that wants
  the ends there repeats them in the file, or writes knots, which are followed.
- A curve with fewer vertices than its order becomes its control points.

## Cameras

`GeoCamera.pose` shows the film's whole width, as Blender does by default, and works out the height from the picture's shape.
The lens shift is in `film_offset_x` and `film_offset_y` (millimetres); `View` has no shift, so `pose` leaves it out. A camera
whose frame times differ from the other objects' is skipped, and the preview says so.

## How it is checked

`tests/geometry_cache.mojo` compares every number with what Blender 5.3's importer reads from `attributes.abc`
(`tests/data/simcache/make.py attributes`). Largest differences: normals 1.8e-7, UVs 3.0e-8, velocities 9.5e-7, curve points
below 1e-5, a point's place in a camera's picture 7.2e-7 of its size.
