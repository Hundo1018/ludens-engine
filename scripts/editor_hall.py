#!/usr/bin/env python3
"""A busy scene for judging the editor's screens: a ruined two-floor hall as editor console lines.

    python3 scripts/editor_hall.py [out.txt]      (default build/editor_hall.txt)

Several hundred bodies in twenty draw materials: tiled floor, brick walls with openings, pillars, a stair to a gallery,
crates in stacks, barrels, rubble, torches, a crowd of capsule characters. The lines run in the editor (scripts/editor_look.mjs
`run`) or through `ludens-core script`. Same seed, same lines."""
import random
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MATERIALS = {  # name: linear colour, roughness, metallic
    "floor_a": ((0.115, 0.105, 0.125), 0.9, 0), "floor_b": ((0.16, 0.145, 0.165), 0.85, 0), "floor_c": ((0.21, 0.17, 0.15), 0.9, 0),
    "brick": ((0.30, 0.11, 0.075), 0.95, 0), "brick_dark": ((0.17, 0.065, 0.055), 0.95, 0), "stone": ((0.27, 0.26, 0.28), 0.8, 0),
    "stone_lit": ((0.46, 0.41, 0.35), 0.8, 0), "wood": ((0.33, 0.17, 0.07), 0.8, 0), "wood_dark": ((0.15, 0.075, 0.035), 0.8, 0),
    "iron": ((0.23, 0.25, 0.28), 0.35, 0.3), "gold": ((0.85, 0.55, 0.12), 0.3, 0.2), "barrel": ((0.07, 0.20, 0.26), 0.5, 0),
    "barrel_red": ((0.55, 0.06, 0.04), 0.5, 0), "flame": ((1.0, 0.42, 0.06), 1, 0), "moss": ((0.10, 0.24, 0.08), 1, 0),
    "carpet": ((0.38, 0.03, 0.06), 1, 0), "hero": ((0.05, 0.42, 0.72), 0.6, 0), "enemy": ((0.62, 0.07, 0.30), 0.6, 0),
    "enemy_big": ((0.36, 0.10, 0.52), 0.6, 0), "crystal": ((0.10, 0.75, 0.62), 0.2, 0),
}


def hall(seed: int = 7) -> list[str]:
    rnd = random.Random(seed)
    out: list[str] = []
    groups: dict[str, list[str]] = {name: [] for name in MATERIALS}

    def box(mat: str, x: float, y: float, z: float, hx: float, hy: float, hz: float, mass: float = 0) -> None:
        groups[mat].append(f"add_box {x:.2f} {y:.2f} {z:.2f} {hx:.2f} {hy:.2f} {hz:.2f} {mass:g}")

    def ball(mat: str, x: float, y: float, z: float, r: float, mass: float) -> None:
        groups[mat].append(f"add_sphere {x:.2f} {y:.2f} {z:.2f} {r:.2f} {mass:g}")

    def pill(mat: str, x: float, y: float, z: float, r: float, half: float, mass: float) -> None:
        groups[mat].append(f"add_capsule {x:.2f} {y:.2f} {z:.2f} {r:.2f} {half:.2f} {mass:g}")

    for i in range(-6, 6):  # floor tiles over the default floor (its top is y 0)
        for j in range(-5, 5):
            carpet = i in (-1, 0)
            mat = "carpet" if carpet else rnd.choice(["floor_a", "floor_a", "floor_b", "floor_b", "floor_c"])
            box(mat, i * 2 + 1, 0.05, j * 2 + 1, 0.98, 0.05, 0.98)
    for _side, z in ((-1, -10.4), (1, None)):  # the back wall in courses, with a gate
        if z is None:
            continue
        for row in range(6):
            for i in range(-6, 6):
                if i in (-1, 0) and row < 4:
                    continue
                box(rnd.choice(["brick", "brick", "brick_dark"]), i * 2 + 1, 0.5 + row, z, 0.98, 0.48, 0.4)
    for row in range(5):  # the left wall, broken towards the camera
        for j in range(-5, 5 - row):
            box(rnd.choice(["brick", "brick_dark", "brick"]), -12.4, 0.5 + row, j * 2 + 1, 0.4, 0.48, 0.98)
    for x in (-8, -4, 4, 8):  # pillars with a base and a capital
        for z in (-6, 0):
            box("stone", x, 0.35, z, 0.75, 0.25, 0.75)
            box("stone_lit", x, 2.6, z, 0.45, 2.0, 0.45)
            box("stone", x, 4.8, z, 0.75, 0.2, 0.75)
            box("iron", x, 2.4, z + 0.55, 0.08, 0.35, 0.08)
            ball("flame", x, 2.95, z + 0.6, 0.18, 0)
    for i in range(8):  # a stair to the gallery on the right
        box("stone", 5.0 + i * 0.8, 0.25 + i * 0.35, -8.6, 0.42, 0.25 + i * 0.35 * 0.5, 1.2)
    box("wood", 11.5, 3.1, -3.0, 1.6, 0.12, 6.5)
    for j in range(8):
        box("wood_dark", 10.0, 3.7, -9 + j * 1.7, 0.08, 0.5, 0.08)
    box("wood_dark", 10.0, 4.25, -3.0, 0.1, 0.06, 6.4)
    for x, z, n in ((-9.5, -7.8, 4), (-6.4, 3.4, 3), (6.6, 3.2, 4), (9.0, 1.5, 3), (-2.9, -8.4, 3)):  # crates
        for row in range(n):
            for i in range(n - row):
                box("wood" if (i + row) % 3 else "wood_dark", x + i * 0.92 + row * 0.46, 0.55 + row * 0.9, z, 0.43, 0.44, 0.43, 12)
    for x, z in ((-10.6, -3.2), (-10.7, -2.0), (-9.7, -2.6), (3.0, 4.6), (4.0, 5.0), (9.6, -5.6), (10.4, 4.2), (-3.4, 5.8)):
        pill(rnd.choice(["barrel", "barrel_red", "barrel"]), x, 0.95, z, 0.42, 0.42, 20)
    for _ in range(46):  # rubble and moss under the broken wall
        s = rnd.uniform(0.08, 0.3)
        box(rnd.choice(["brick", "brick_dark", "stone", "moss"]), rnd.uniform(-11.6, -6), 0.1 + s, rnd.uniform(3.5, 9.4), s, s, s * rnd.uniform(0.6, 1.4), 3)
    for x, z in ((-1.8, 1.0), (1.9, -1.6), (0.3, -4.8), (-6.0, -3.4), (6.1, -2.4), (2.6, 1.9), (-3.9, 2.4), (7.4, -5.0), (-7.6, 0.9)):
        pill("enemy", x, 1.0, z, 0.32, 0.5, 60)
        ball("gold", x, 2.1, z, 0.12, 1)
    pill("enemy_big", 0.0, 1.55, -7.4, 0.65, 0.8, 200)
    pill("hero", 0.4, 1.0, 4.2, 0.34, 0.5, 70)
    for i in range(18):  # crystals and coins along the carpet
        ball("crystal" if i % 3 == 0 else "gold", -1.4 + (i % 2) * 2.8, 0.3, 7.5 - i * 0.85, 0.16, 1)

    for name, (rgb, rough, metal) in MATERIALS.items():
        out += [f"material_new {name} pbr", f"material_set {name} color {rgb[0]:g} {rgb[1]:g} {rgb[2]:g}"]
        if rough != 0.5:  # 0.5 is what a new material has: setting it again is refused
            out.append(f"material_set {name} roughness {rough:g}")
        if metal:
            out.append(f"material_set {name} metallic {metal:g}")
    for name, lines in groups.items():  # an add selects the new body, so the next line gives it its material
        for add in lines:
            out += [add, f"body_material {name} selection"]
    out.append("deselect")
    return out


SHEET = """event 0 once
when tick_mod 1
do set hp 250
do set score 0
event 1
when touching @HERO @BOSS
when pressed fire
do add hp -12
do sound 3
event 2 once
when var score >= 10
do scene level2
do sound 7
event 3
when tick_mod 180
when in boss angry
do spawn_sphere spark 0 6 -7 0.2 1
event 4
when below @HERO -4
do remove @HERO
do emit hero_fell
machine boss
state patrol
state angry
state phase2
state down
go patrol angry when var hp < 200
go angry phase2 when var hp < 120
go angry patrol when on calm
go phase2 down when var hp < 1"""
DIALOGUE = """var gold = 5
=== greet
merchant: 歡迎，旅人。外面的火把還亮著嗎？
hero: 亮著，可是牆塌了一半。
merchant: 那就快點選吧。
* 買一把劍 ? gold >= 10 ~ gold += -10 -> bought
* 打聽首領的弱點 -> rumour
* 離開 -> END
=== bought
merchant: 好眼光。小心右邊的樓梯。
-> END
=== rumour
merchant: 牠生氣以後，會先往左邊衝。
-> greet"""
GRAPH = ["graph_type animation", "graph_add 0 clip", "graph_set 0 name idle", "graph_add 1 clip", "graph_set 1 name run", "graph_add 2 blend2",
         "graph_wire 0.out 2.a", "graph_wire 1.out 2.b", "graph_add 3 clip", "graph_set 3 name jump", "graph_add 4 output", "graph_wire 2.out 4.pose"]
CURVE = ["curve_add 0 0 0 0", "curve_add 1.5 2.4 0 1", "curve_add 3 1.1 0 2", "curve_add 4.2 3.0 0 3", "curve_add 6 0.4 0 4"]


def pages() -> list[str]:
    """Contents for the editor's pages: an event sheet with a state machine, a dialogue, an animation graph, a curve."""
    names = [line.split()[1] for line in hall() if line.startswith("body_material ")]  # in the order of the bodies, after the floor
    text = SHEET.replace("@HERO", f"@{names.index('hero') + 1}").replace("@BOSS", f"@{names.index('enemy_big') + 1}")
    lines = text.splitlines()
    at = next(i for i, line in enumerate(lines) if line.startswith("machine"))
    # every line must parse with the ones before it: the machine first, then the events above it (one asks for its state)
    out = [f"sheet_insert {i} {line}" for i, line in enumerate(lines[at:])]
    out += [f"sheet_insert {i} {line}" for i, line in enumerate(lines[:at])]
    # a choice needs its target section: the section heads first, then their lines, the last section first
    blocks: list[list[str]] = [[]]
    for line in DIALOGUE.splitlines():
        if line.startswith("==="):
            blocks.append([])
        blocks[-1].append(line)
    heads = blocks[0] + [b[0] for b in blocks[1:]]
    out += [f"dialogue_insert {i} {line}" for i, line in enumerate(heads)]
    for n in range(len(blocks) - 1, 0, -1):
        late = blocks[n][1:] if n < len(blocks) - 1 else blocks[n][1:-1]  # the last section goes back to the first: that line is last
        out += [f"dialogue_insert {len(blocks[0]) + n + i} {line}" for i, line in enumerate(late)]
    out.append(f"dialogue_insert {len(DIALOGUE.splitlines()) - 1} {blocks[-1][-1]}")
    return out + GRAPH + CURVE


def weapons(rows: int = 600) -> tuple[str, str]:
    """A data table of `rows` weapons, three with a damage over the schema's limit, and its schema."""
    kinds, names = ["sword", "bow", "axe", "spear", "staff"], ["鐵劍", "獵弓", "戰斧", "長槍", "法杖"]
    table = "ludens-table 1 schema 1\n"
    for i in range(rows):
        k = f"weapons.w{i:03d}."
        damage = 250 if i < 3 else (i * 37) % 101
        table += f'{k}name = "{names[i % 5]} {i}"\n{k}kind = {kinds[i % 5]}\n{k}damage = {damage}\n{k}weight = {i % 10 + 1}\n'
    w = "weapons.schema."
    schema = (f'ludens-schema 1\n{w}version = 1\n{w}name.kind = string\n{w}name.default = ""\n{w}kind.kind = enumeration\n'
              f"{w}kind.values = sword bow axe spear staff\n{w}kind.default = sword\n{w}damage.kind = integer\n{w}damage.required = true\n"
              f"{w}damage.min = 0\n{w}damage.max = 100\n{w}weight.kind = integer\n{w}weight.min = 0\n{w}weight.default = 1\n")
    return table, schema


def write_scene(out: Path) -> None:
    """The hall as a scene file, made by the headless editor (`build/ludens-core`) from its own floor and the lines above."""
    import build_core
    core = str(build_core.core())
    out.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run([core, "demo", str(out)], check=True, stdout=subprocess.DEVNULL)
    rows = subprocess.run([core, "list", str(out)], check=True, capture_output=True, text=True).stdout.splitlines()
    props = [r.split()[0] for r in rows if r.split()][1:]  # everything but the floor
    lines = out.with_suffix(".lines")
    lines.write_text("\n".join([f"delete_body {h}" for h in props] + hall()) + "\n")
    try:
        subprocess.run([core, "script", str(out), str(lines)], check=True, stdout=subprocess.DEVNULL)
    finally:
        lines.unlink()


if __name__ == "__main__":
    path = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "build/editor_hall.txt"
    lines = hall()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n")
    path.with_name("editor_pages.txt").write_text("\n".join(pages()) + "\n")
    table, schema = weapons()
    path.with_name("weapons.table").write_text(table)
    path.with_name("weapons.schema").write_text(schema)
    print(f"editor_hall: {sum(1 for x in lines if x.startswith('add_'))} bodies, {len(MATERIALS)} materials, {len(lines)} lines -> {path}")
