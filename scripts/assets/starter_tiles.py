"""The 2D tileset of the starter pack (ludens-engine #155; docs/starter-pack.md): 96 tiles of 16 x 16 pixels and a room built
from them, as a PNG sheet with a Tiled tileset (.tsj) and a Tiled map (.tmj). gen_starter.py writes the files.

Every pixel follows from the rules and the letter pictures below; there is no drawn source. The look is the pack's grid
textures': grey bodies, orange where a character can stand, one dark outline round everything solid."""
import io
import json

T = 16
COLS, ROWS = 16, 6
GROUND, BACK = 1, 2  # the terrain ids for game/tilemap.mojo `autotile`

# one letter per colour, for the pictures; '.' is transparent
PAL = {
    "k": (28, 30, 36, 255),  # outline
    "g": (74, 78, 86, 255), "h": (64, 67, 75, 255), "l": (122, 127, 137, 255), "w": (226, 230, 236, 255),  # greys
    "o": (230, 140, 50, 255), "O": (250, 184, 96, 255), "d": (164, 92, 30, 255),  # orange, light, dark
    "b": (48, 54, 70, 255), "B": (38, 43, 57, 255),  # the wall behind
    "n": (150, 100, 58, 255), "N": (112, 72, 42, 255),  # wood
    "y": (250, 206, 70, 255), "Y": (196, 140, 32, 255),  # gold
    "r": (222, 66, 62, 255), "R": (150, 36, 44, 255),
    "c": (90, 210, 230, 255), "C": (40, 130, 180, 255),
    "e": (92, 200, 110, 255), "E": (44, 130, 74, 255),
    "u": (56, 126, 200, 200), "U": (150, 206, 246, 230),  # water, see-through
    "f": (232, 88, 36, 255), "F": (255, 210, 90, 255),  # lava
}


def blob_masks() -> list[int]:
    """The 47 masks of the 8-neighbour rule, bits N NE E SE S SW W NW: a corner only with both of its edges."""
    out = []
    for m in range(256):
        if all(not m >> k & 1 or (m >> k - 1 & 1 and m >> (k + 1) % 8 & 1) for k in (1, 3, 5, 7)):
            out.append(m)
    return out


BLOB = blob_masks()


def ground(m: int) -> list[str]:
    """A ground tile: an outline along every open side, a cap to stand on where the top is open."""
    n, ne, e, se, s, sw, w, nw = (bool(m >> k & 1) for k in range(8))
    rows = []
    for y in range(T):
        row = ""
        for x in range(T):
            r, b = T - 1 - x, T - 1 - y
            sides = min(99 if w else x, 99 if e else r, 99 if s else b)
            corners = min(99 if sw or not (s and w) else max(x, b), 99 if se or not (s and e) else max(r, b))
            # the ground beside a wall ends in the cap's five rows: the outline goes down as far
            wall = (n and w and not nw and x == 0 and y < 5) or (n and e and not ne and r == 0 and y < 5)
            if (not n and not w and x + y == 0) or (not n and not e and r + y == 0) or (not s and not w and x + b == 0) or (not s and not e and r + b == 0):
                p = "."  # one pixel off each outer corner
            elif min(sides, corners) == 0 or (not n and y == 0) or wall:
                p = "k"
            elif not n and y < 5:
                p = "Oood"[y - 1]
            elif min(sides, corners) == 1:  # lit from the top left
                p = "l" if (not w and x == 1) or (n and w and not nw and max(x, y) == 1) else "h"
            else:
                p = "h" if (x, y) in SPECKS else "g"
            row += p
        rows.append(row)
    return rows


SPECKS = {(4, 7), (5, 7), (11, 9), (12, 9), (7, 12), (8, 12), (13, 6), (3, 11)}


def back(m: int) -> list[str]:
    """The wall behind the room (4-neighbour rule, bits N E S W): plates with a darker edge where it ends."""
    rows = []
    for y in range(T):
        row = ""
        for x in range(T):
            d = min(99 if m & 1 else y, 99 if m & 2 else T - 1 - x, 99 if m & 4 else T - 1 - y, 99 if m & 8 else x)
            row += "k" if d == 0 else "B" if d == 1 or x == T - 1 or y == T - 1 else "b"
        rows.append(row)
    return rows


def mirror(left: str) -> list[str]:
    """A picture symmetric about its vertical middle, from its left half."""
    return [h + h[::-1] for h in left.split()]


def platform(left: bool, right: bool) -> list[str]:
    """A thin platform; `left` / `right`: it ends on that side."""
    rows = ["." * T for _ in range(T)]
    for y, body in enumerate("kOodk"):
        row = body * T
        if body != "k":
            row = ("k" if left else row[0]) + row[1:-1] + ("k" if right else row[-1])
        elif y == 0 or y == 4:
            row = ("." if left else "k") + row[1:-1] + ("." if right else "k")
        rows[y] = row
    for y in (5, 6, 7):  # a bracket under each end
        foot = "k" + "d" * (7 - y) + "k" if y < 7 else "kk"
        rows[y] = (foot if left else "").ljust(8, ".") + (foot if right else "").ljust(8, ".")[::-1]
    return rows


LADDER = mirror("..knnk.. ..knnk.. ..knnkkk ..knnOOO ..knnnnn ..knnkkk ..knnk.. ..knnk.. " * 2)
LADDER_TOP = mirror(".kkkkkkk .kOOOOOO .kkkkkkk ..knnk.. " + "..knnk.. ..knnk.. ..knnk.. ..knnk.. " + "..knnk.. ..knnk.. ..knnkkk ..knnOOO ..knnnnn ..knnkkk ..knnk.. ..knnk..")
SPIKES = ["." * T] * 7 + [h * 2 for h in "...kk... ...wk... ..kwlk.. ..kwlk.. .kwwllk. .kwwllk. kwwlllhk".split()] + ["klllllllllllllhk", "k" * T]
CRATE = mirror("kkkkkkkk knnnnnnn knNNNNNN knNnnnnn knNNnnnn knNNNnnn knNnNNnn knNnnNNn knNnnnNN knNnnNNn knNnNNnn knNNNnnn knNNnnnn knNNNNNN knnnnnnn kkkkkkkk")
DOOR_TOP = mirror("....kkkk ..kkllll .kllkkkk .klknnnn kllknnnn klknnNNN klknNNNN klknNNNN klknNNNN klknNNNN klknnNNN klknnnnn klknnnnn klknnnnn klknnNNN klknNNNN")
DOOR = mirror("klknNNNN klknNNNN klknNNNN klknnNNN klknnnnn klknnnnn klknnnnn klknnnnn klknnNNN klknNNNN klknNNNN klknNNNN klknnNNN klknnnnn klknnnnn kkkkkkkk")
DOOR = [r[:11] + "yy" + r[13:] if y in (4, 5) else r for y, r in enumerate(DOOR)]
OPEN_TOP = mirror("....kkkk ..kkllll .kllkkkk .klkkkkk kllkkkkk " + "klkkkkkk " * 11)
OPEN = mirror("klkkkkkk " * 15 + "kkkkkkkk")
SLAB = ["." * T] * 8 + [".kkkkkkkkkkkkkk.", "kOOOOOOOOOOOOOOk", "kooooooooooooook", "kddddddddddddddk", "kggggggggggggggk", "kggggggggggggggk", "kggggggggggggggk", ".kkkkkkkkkkkkkk."]
BRICK = ["k" * T, "klllllllkllllllk", "kgggggggkggggggk", "kgggggggkggggggk", "khhhhhhhkhhhhhhk", "k" * T, "klllkllllllkllll", "kgggkggggggkgggg", "kgggkggggggkgggg", "khhhkhhhhhhkhhhh",
         "k" * T, "klllllllkllllllk", "kgggggggkggggggk", "kgggggggkggggggk", "khhhhhhhkhhhhhhk", "k" * T]
METAL = mirror("kkkkkkkk kwllllll klggggggg klgkkggg klgkwggg klgggggg klgggggg klgggggg klgggggg klgggggg klgggggg klgkkggg klgkwggg klgggggg klhhhhhh kkkkkkkk".replace("klggggggg", "klgggggg"))
SPRING = ["." * T] * 6 + ["kkkkkkkkkkkkkkkk", "krrrrrrrrrrrrrRk", "kkkkkkkkkkkkkkkk", "..kwwwwwwwwwk...", "...kkkkkkkwwwk..", "..kwwwwwwwwwk...", "..kwwwkkkkkkk...", ".kkkkkkkkkkkkkk.", ".kllllllllllllk.", "kkkkkkkkkkkkkkkk"]
COINS = [mirror(s) for s in (
    "........ ........ .....kkk ....kyyy ...kyyyy ..kyyYYY ..kyyYyy ..kyyYyy ..kyyYyy ..kyyYyy ..kyyYYY ...kyyyy ....kYYY .....kkk ........ ........",
    "........ ........ ......kk .....kyy ....kyyy ...kyyYY ...kyyYy ...kyyYy ...kyyYy ...kyyYy ...kyyYY ....kyyy .....kYY ......kk ........ ........",
    "........ ........ ......kk ......ky ......ky ......ky ......ky ......ky ......ky ......ky ......ky ......ky ......kY ......kk ........ ........",
)]
COINS.append([r[::-1] for r in COINS[1]])
KEY = ["." * T] * 4 + ["..kkkk..........", ".kyyyyk.........", "kyykkyykkkkkkkk.", "kyk..kyyyyyyyyyk", "kyk..kyYYYYYYyyk", "kyykkyykkkkkyykk", ".kyyyyk....kyyk.", "..kkkk......kk.."] + ["." * T] * 4
HEART = ["." * T] * 2 + mirror(".....kk. ...kkrrk ..krrrrr .krrrrrr .krrrrrr .krrrrrr .krrrrrr ..krrrrr ...krrrr ....kRRR .....kRR ......kR .......k") + ["." * T]
HEART = [r[:4] + "ww" + r[6:] if y == 4 else r[:3] + "w" + r[4:] if y == 5 else r for y, r in enumerate(HEART)]
GEM = ["." * T] * 3 + mirror("...kkkkk ..kccccc .kcccccc kccccccc kCCCCCCC .kCccccc ..kCcccc ...kCccc ....kCcc .....kCC ......kC .......k") + ["." * T]
GEM = [r[:4] + "www" + r[7:] if y == 4 else r[:3] + "ww" + r[5:] if y == 5 else r for y, r in enumerate(GEM)]
BONUS = ["k" * T, "kyyyyyyyyyyyyyyk", "kyYyyyyyyyyyyYyk", "kyyyyykkkkyyyyyk", "kyyyykwwwwkyyyyk", "kyyyykwkkwkyyyyk", "kyyyyykykwkyyyyk", "kyyyyyyykwkyyyyk",
         "kyyyyyykwkyyyyyk", "kyyyyyykwkyyyyyk", "kyyyyyyykyyyyyyk", "kyyyyyykwkyyyyyk", "kyyyyyyykyyyyyyk", "kyYyyyyyyyyyyYyk", "kYYYYYYYYYYYYYYk", "k" * T]
USED = mirror("kkkkkkkk kNNNNNNN kNkNNNNN kNNNNNNN " + "kNNNNNNN " * 9 + "kNkNNNNN kNNNNNNN kkkkkkkk")
FLAG = ["..kk............", ".kwwk...........", ".kwwkkkkkkk.....", "..klkeeeeeekkk..", "..klkeeeeeeeeek.", "..klkeeeeeeeek..", "..klkeeeeeeek...", "..klkEEEEEEEEk..", "..klkkkkkkkkkk..", "..klk..........."] + ["..klk..........."] * 5 + [".kkkkk.........."]
SIGN = ["." * T] * 2 + ["kkkkkkkkkkkkkkkk", "knnnnnnnnnnnnnnk", "knnnnnnnkknnnnnk", "knnnnnnnkwknnnnk", "knkkkkkkkwwknnnk", "knkwwwwwwwwwknnk", "knkkkkkkkwwknnnk", "knnnnnnnkwknnnnk", "kNNNNNNNkkNNNNNk", "kkkkkkkkkkkkkkkk"] + mirror("......kn " * 4)
BUTTON = ["." * T] * 10 + mirror("....kkkk ...krrrr ...kRRRR .kkkkkkk .kllllll kkkkkkkk")
WAVE = [0, 0, 1, 1, 2, 2, 1, 1, 0, 0, 1, 1, 2, 2, 1, 1]


def liquid(top: bool, light: str, body: str) -> list[str]:
    """Water or lava; the surface has a wave that meets itself at the tile's sides."""
    return ["".join("." if top and y < 4 + WAVE[x] else light if top and y < 6 + WAVE[x] else body for x in range(T)) for y in range(T)]


FULL = (0, 0, T, T)
# after the 47 ground tiles, one empty and the 16 back tiles: name, picture, collision rectangle (tile pixels from the top)
THINGS = [
    ("platform left end", platform(True, False), (0, 0, T, 5)), ("platform", platform(False, False), (0, 0, T, 5)),
    ("platform right end", platform(False, True), (0, 0, T, 5)), ("platform, one tile", platform(True, True), (0, 0, T, 5)),
    ("ladder", LADDER, None), ("ladder top", LADDER_TOP, (0, 0, T, 3)), ("spikes", SPIKES, (2, 9, 12, 7)), ("crate", CRATE, FULL),
    ("door, top", DOOR_TOP, None), ("door, bottom", DOOR, None), ("open door, top", OPEN_TOP, None), ("open door, bottom", OPEN, None),
    ("half block", SLAB, (0, 8, T, 8)), ("bricks", BRICK, FULL), ("metal block", METAL, FULL), ("spring", SPRING, (0, 6, T, 10)),
    ("coin 1", COINS[0], None), ("coin 2", COINS[1], None), ("coin 3", COINS[2], None), ("coin 4", COINS[3], None),
    ("key", KEY, None), ("heart", HEART, None), ("gem", GEM, None), ("bonus block", BONUS, FULL), ("bonus block, used", USED, FULL),
    ("flag", FLAG, None), ("sign", SIGN, None), ("button", BUTTON, None),
    ("water surface", liquid(True, "U", "u"), None), ("water", liquid(False, "U", "u"), None),
    ("lava surface", liquid(True, "F", "f"), None), ("lava", liquid(False, "F", "f"), None),
]
FIRST_BACK, FIRST_THING = 48, 64
ID = {name: FIRST_THING + k for k, (name, _, _) in enumerate(THINGS)}


def pictures() -> list[list[str]]:
    out = [ground(m) for m in BLOB] + [["." * T] * T] + [back(m) for m in range(16)] + [p for _, p, _ in THINGS]
    if len(out) != COLS * ROWS:
        raise SystemExit(f"starter_tiles: {len(out)} tiles for a sheet of {COLS * ROWS}")
    for k, p in enumerate(out):
        if len(p) != T or any(len(r) != T for r in p):
            raise SystemExit(f"starter_tiles: tile {k} is not {T} x {T}: {[len(r) for r in p]}")
    return out


def sheet() -> bytes:
    from PIL import Image
    img = Image.new("RGBA", (COLS * T, ROWS * T), (0, 0, 0, 0))
    px = img.load()
    for k, p in enumerate(pictures()):
        for y, row in enumerate(p):
            for x, c in enumerate(row):
                if c != ".":
                    px[k % COLS * T + x, k // COLS * T + y] = PAL[c]
    out = io.BytesIO()
    img.save(out, "PNG")
    return out.getvalue()


def prop(name: str, value) -> dict:
    return {"name": name, "type": "int" if isinstance(value, int) else "string", "value": value}


def tileset() -> dict:
    """The Tiled tileset: collision rectangles, the autotile properties, and the same rules as Tiled terrain
    brushes (without the tile that has no neighbour: Tiled drops a tile with no terrain on any side from a set)."""
    tiles = []

    def add(i: int, terrain: int, rule: str, mask: int, rect) -> None:
        t: dict = {"id": i}
        if i >= FIRST_THING:
            t["type"] = THINGS[i - FIRST_THING][0]  # Tiled shows it as the tile's class
        if terrain:
            t["properties"] = [prop("mask", mask), prop("rule", rule), prop("terrain", terrain)]
        if rect:
            x, y, w, h = rect
            t["objectgroup"] = {"draworder": "index", "name": "", "objects": [
                {"height": h, "id": 1, "name": "", "rotation": 0, "type": "", "visible": True, "width": w, "x": x, "y": y}],
                "opacity": 1, "type": "objectgroup", "visible": True, "x": 0, "y": 0}
        if len(t) > 1:
            tiles.append(t)

    for i, m in enumerate(BLOB):
        add(i, GROUND, "blob", m, FULL)
    for m in range(16):
        add(FIRST_BACK + m, BACK, "4", m, None)
    for k, (_, _, rect) in enumerate(THINGS):
        add(FIRST_THING + k, 0, "", 0, rect)
    coin = ID["coin 1"]
    next(t for t in tiles if t["id"] == coin)["animation"] = [{"duration": 120, "tileid": coin + k} for k in range(4)]
    tiles.sort(key=lambda t: t["id"])

    def wang(name: str, kind: str, colour: str, ids: list[tuple[int, list[int]]]) -> dict:
        return {"name": name, "type": kind, "tile": ids[-1][0], "colors": [{"color": colour, "name": name, "probability": 1, "tile": ids[-1][0]}],
                "wangtiles": [{"tileid": i, "wangid": w} for i, w in ids]}

    return {"type": "tileset", "version": "1.10", "tiledversion": "1.10.2", "name": "tiles", "image": "tiles.png", "imagewidth": COLS * T, "imageheight": ROWS * T,
            "tilewidth": T, "tileheight": T, "columns": COLS, "tilecount": COLS * ROWS, "margin": 0, "spacing": 0, "tiles": tiles,
            "wangsets": [wang("ground", "mixed", "#e68c32", [(i, [m >> k & 1 for k in range(8)]) for i, m in enumerate(BLOB) if m]),
                         wang("back wall", "edge", "#303646", [(FIRST_BACK + m, [m & 1, 0, m >> 1 & 1, 0, m >> 2 & 1, 0, m >> 3 & 1, 0]) for m in range(1, 16)])]}


# The room, one letter a cell: '#' ground, '.' the wall behind, ' ' open sky, the rest in LETTERS. A door is its bottom half, a
# platform's ends follow from its neighbours, and a ladder's top is the cell where a platform or the ground would be.
ROOM = """
#######                          #######
####                                ####
###                                  ###
###     o o                       o  ###
###    _____      ?%?           ____ ###
###.........                 .........##
###.........     g    h      .........##
##..........T##############T.........d##
##..........H##############H......xM####
##.o.o.o....H..............H.....#######
##T#######..H..............H....########
##H#######..H..___...___...H...#########
##H.........H..............H..........##
##H.........H....o.o.o.....H..__.......#
##H..f......H..%%%...==....H...a..x..E.#
##H.####~~~~###########..##########,,###
##H.####~~~~###########^^##########,,###
##H....#~~~~#######################,,###
##HsK.D.################################
########################################
"""
LETTERS = {"T": "ladder top", "H": "ladder", "^": "spikes", "x": "crate", "E": "open door, bottom", "D": "door, bottom", "=": "half block", "%": "bricks",
           "M": "metal block", "s": "spring", "o": "coin 1", "K": "key", "h": "heart", "g": "gem", "?": "bonus block", "f": "flag", "a": "sign", "d": "button",
           "~": "water", ",": "lava", "_": "platform"}
LAYERS = {"blocks": "x=%M?s", "platforms": "_T", "hazards": "^,", "things": "HEDoKhgfad", "water": "~"}


def neighbours(cells: set[tuple[int, int]], c: int, r: int, cols: int, rows: int) -> int:
    """The 8 bits N NE E SE S SW W NW; outside the map counts as the same, as `autotile` does."""
    m = 0
    for k, (dc, dr) in enumerate(((0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1))):
        x, y = c + dc, r + dr
        if not (0 <= x < cols and 0 <= y < rows) or (x, y) in cells:
            m |= 1 << k
    return sum(1 << k for k in range(8) if m >> k & 1 and (k % 2 == 0 or (m >> k - 1 & 1 and m >> (k + 1) % 8 & 1)))


def room() -> dict:
    """The example map: every kind of tile, in the layers a game would keep apart."""
    lines = ROOM.strip("\n").split("\n")
    cols, rows = len(lines[0]), len(lines)
    if any(len(x) != cols for x in lines):
        raise SystemExit(f"starter_tiles: the room's rows are {[len(x) for x in lines]} long")
    at = {(c, r): lines[r][c] for r in range(rows) for c in range(cols)}
    solid = {k for k, v in at.items() if v == "#"}
    # a thing stands before the sky if the sky is beside it, past the things next to it
    sky = {(c, r) for (c, r), v in at.items() if v == " " or (v in LETTERS and " " in (lines[r][:c].rstrip("".join(LETTERS))[-1:], lines[r][c + 1:].lstrip("".join(LETTERS))[:1]))}
    wall = set(at) - sky
    layers = {"back": [0] * (cols * rows), "ground": [0] * (cols * rows), **{n: [0] * (cols * rows) for n in LAYERS}}
    for (c, r), v in at.items():
        i = r * cols + c
        if v == "#":
            layers["ground"][i] = 1 + BLOB.index(neighbours(solid, c, r, cols, rows))
        near = {(c + dc, r + dr) for dc in (-1, 0, 1) for dr in (-1, 0, 1)} & set(at)
        # under ground that touches the wall too, or its cut corners would show the sky
        if (c, r) in wall and (v != "#" or (near - solid and not near & sky)):
            m = neighbours(wall, c, r, cols, rows)
            layers["back"][i] = 1 + FIRST_BACK + (m & 1 | m >> 1 & 2 | m >> 2 & 4 | m >> 3 & 8)
        if v in "# .":
            continue
        name = LETTERS[v]
        if v == "_":
            ends = (at.get((c - 1, r)) != "_", at.get((c + 1, r)) != "_")
            name = {(True, False): "platform left end", (False, False): "platform", (False, True): "platform right end", (True, True): "platform, one tile"}[ends]
        elif v in "~," and at.get((c, r - 1)) != v:
            name += " surface"
        layer = next(n for n, letters in LAYERS.items() if v in letters)
        layers[layer][i] = 1 + ID[name]
        if v in "DE":
            layers[layer][i - cols] = 1 + ID[name.replace("bottom", "top")]
    out = []
    for k, (name, data) in enumerate(layers.items()):
        out.append({"id": k + 1, "name": name, "type": "tilelayer", "width": cols, "height": rows, "x": 0, "y": 0, "opacity": 1, "visible": True, "data": data,
                    "properties": [prop("order", k), prop("sort_layer", "background" if name == "back" else "world")]})
    return {"type": "map", "version": "1.10", "tiledversion": "1.10.2", "orientation": "orthogonal", "renderorder": "right-down", "infinite": False, "width": cols,
            "height": rows, "tilewidth": T, "tileheight": T, "nextlayerid": len(out) + 1, "nextobjectid": 1, "layers": out,
            "tilesets": [{"firstgid": 1, "source": "tiles.tsj"}]}


def files() -> dict[str, bytes]:
    """The sources: the sheet, its Tiled tileset and the room."""
    return {"tiles.png": sheet(), "tiles.tsj": (json.dumps(tileset(), separators=(",", ":")) + "\n").encode(),
            "room.tmj": (json.dumps(room(), separators=(",", ":")) + "\n").encode()}
