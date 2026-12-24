#!/usr/bin/env python3
"""Renders the desk of the README picture with Blender: a main screen, and a XENEON EDGE standing in portrait next to
it with its screen dark. The screens, the keyboard, the mouse and the mug are modelled here. The wood, the felt, the
plants, the vase, the notebook, the pens and the light of the room are scans from Poly Haven (polyhaven.com), all CC0:
public domain, free to use without credit. They are downloaded once, into build/mockup.
screen.jpg, on the main screen, is a screenshot of a Mac in which every name, project and avatar was replaced by a
made-up one.

Only needed to change the desk itself. A new screenshot of the app is put on it by compose.py.

    pip install bpy==5.3.1 numpy==2.5.5 pillow==13.0.0      (this bpy needs Python 3.13)
    python3 scripts/mockup/desk.py [--draft]

Writes desk.jpg, and desk.json with the corners of the EDGE's screen in it; --draft writes a quick small desk.jpg to the
temporary folder instead. 1 unit is 10 cm."""
import json
import math
import pathlib
import subprocess
import sys
import tempfile

import bpy
from bpy_extras.object_utils import world_to_camera_view
from mathutils import Euler, Matrix, Vector

here = pathlib.Path(__file__).resolve().parent
root = here.parent.parent
mac = here / "screen.jpg"
draft = "--draft" in sys.argv
W, H = 2000, 1250

# What desk.py takes from github.com/zuujis-cc0/polyhaven-<name>, a copy of Poly Haven, and at which commit.
SCANS = {
    "hdris-interiors": ("2c1737764f7480708b4dbc7935a58bb7e360e6f2", ["reading_room"]),
    "textures-wood-2": ("a6394e320168c8dc6dd5b69386483dc3645e7da5", ["oak_veneer_01/2k"]),
    "textures-textiles-and-leather": ("2dd8f809852102bc16d85956adedb52b5bf7c4b7", ["caban/2k"]),
    "models-nature-5": ("5a7479b151be60729601d99b05d989fd6b8006aa",
                        ["potted_plant_01/2k", "potted_plant_02/2k", "potted_plant_04/2k"]),
    "models-decor-and-art": ("3f9d80e2759c8f0940d39aef55d6408c13c379e7", ["ceramic_vase_01/1k"]),
    "models-office-and-stationery": ("d698150930f954eb7f6407518de0ef04467cd856",
                                     ["binder_notebook/2k", "stationery_supplies/2k"]),
}

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene


# ---------------------------------------------------------------- helpers

def material(name, color, rough=0.5, metal=0.0, **inputs):
    m = bpy.data.materials.new(name)
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*color, 1)
    b.inputs["Roughness"].default_value = rough
    b.inputs["Metallic"].default_value = metal
    for k, v in inputs.items():
        b.inputs[k.replace("_", " ")].default_value = v
    return m


def finish(o, mat, bevel=0.0, parent=None, smooth=True):
    o.data.materials.append(mat)
    if bevel:
        b = o.modifiers.new("bevel", "BEVEL")
        b.width, b.segments, b.limit_method = bevel, 5, "ANGLE"
    if smooth:
        for p in o.data.polygons:
            p.use_smooth = True
        o.modifiers.new("normals", "WEIGHTED_NORMAL")
    if parent:
        o.parent = parent
    return o


def box(size, at, mat, bevel=0.0, parent=None, rot=(0, 0, 0)):
    bpy.ops.mesh.primitive_cube_add(size=1, location=at, rotation=rot)
    o = bpy.context.object
    o.scale = size
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    return finish(o, mat, bevel, parent)


def slab(w, d, h, radius, at, mat, bevel=0.0, parent=None, rot=(0, 0, 0)):
    """A box with rounded corners seen from above (w x d), h thick."""
    pts = []
    for cx, cy, a0 in [(1, 1, 0), (-1, 1, 90), (-1, -1, 180), (1, -1, 270)]:
        for i in range(13):
            a = math.radians(a0 + i * 7.5)
            pts.append((cx * (w / 2 - radius) + radius * math.cos(a), cy * (d / 2 - radius) + radius * math.sin(a)))
    n = len(pts)
    verts = [(x, y, z) for z in (-h / 2, h / 2) for x, y in pts]
    faces = [tuple(reversed(range(n))), tuple(range(n, 2 * n))]
    faces += [(i, (i + 1) % n, n + (i + 1) % n, n + i) for i in range(n)]
    me = bpy.data.meshes.new("slab")
    me.from_pydata(verts, [], faces)
    o = bpy.data.objects.new("slab", me)
    scene.collection.objects.link(o)
    o.location, o.rotation_euler = at, rot
    return finish(o, mat, bevel, parent)


def lathe(profile, at, mat, steps=96):
    verts = [(r * math.cos(2 * math.pi * i / steps), r * math.sin(2 * math.pi * i / steps), z)
             for r, z in profile for i in range(steps)]
    faces = [(j * steps + i, j * steps + (i + 1) % steps, (j + 1) * steps + (i + 1) % steps, (j + 1) * steps + i)
             for j in range(len(profile) - 1) for i in range(steps)]
    me = bpy.data.meshes.new("lathe")
    me.from_pydata(verts, [], faces)
    o = bpy.data.objects.new("lathe", me)
    scene.collection.objects.link(o)
    o.location = at
    return finish(o, mat)


def empty(at, rot=(0, 0, 0)):
    o = bpy.data.objects.new("group", None)
    scene.collection.objects.link(o)
    o.location, o.rotation_euler = at, rot
    return o


def screen(w, h, frame, parent, image, glow, visible):
    """A sheet of glass over the whole front, `frame` wider than the picture, and the picture as light in front of it. The
    EDGE's only lights the room and isn't `visible`: compose.py draws that one. The light is clear and shines forward
    only, so the glass mirrors the room but never today's picture, which would stay in it under the later ones."""
    slab(w + 2 * frame, h + 2 * frame, 0.03, 0.06, (0, 0.012, 0), glass, 0.008, parent, (math.pi / 2, 0, 0))
    bpy.ops.mesh.primitive_plane_add(size=1, location=(0, -0.02, 0), rotation=(math.pi / 2, 0, 0))
    o = bpy.context.object
    o.scale = (w, h, 1)
    o.parent = parent
    m = bpy.data.materials.new("glow")
    t = m.node_tree
    t.nodes.clear()
    tex, em, clear, both, side, mix, out = (t.nodes.new(f"ShaderNode{n}") for n in (
        "TexImage", "Emission", "BsdfTransparent", "AddShader", "NewGeometry", "MixShader", "OutputMaterial"))
    tex.image = bpy.data.images.load(str(image))
    em.inputs["Strength"].default_value = glow
    t.links.new(tex.outputs["Color"], em.inputs["Color"])
    t.links.new(side.outputs["Backfacing"], mix.inputs[0])
    t.links.new(em.outputs[0], both.inputs[0])
    t.links.new(clear.outputs[0], both.inputs[1])
    t.links.new(both.outputs[0], mix.inputs[1])
    t.links.new(clear.outputs[0], mix.inputs[2])
    t.links.new(mix.outputs[0], out.inputs["Surface"])
    o.data.materials.append(m)
    o.visible_camera = visible
    o.visible_shadow = False
    return [Vector((x * w / 2, -0.004, z * h / 2)) for x, z in ((-1, 1), (1, 1), (1, -1), (-1, -1))]


# ---------------------------------------------------------------- scanned things: all CC0, from polyhaven.com

def scan(path):
    """Where a scan is on disk: `path` starts with a name in SCANS. A new commit gets a new folder."""
    repo, _, inside = path.partition("/")
    return root / "build/mockup" / f"{repo}-{SCANS[repo][0][:7]}" / inside


def scans():
    """Fetches the few files needed from a public mirror of Poly Haven, once, into the build folder (not in git)."""
    for repo, (commit, paths) in SCANS.items():
        clone = scan(repo)
        if all((clone / p).exists() for p in paths):
            continue
        clone.mkdir(parents=True, exist_ok=True)

        def git(*args):
            subprocess.run(["git", "-C", str(clone), *args], check=True)
        git("init", "-q")
        git("fetch", "-q", "--depth=1", "--filter=blob:none", f"https://github.com/zuujis-cc0/polyhaven-{repo}", commit)
        # The promised files are fetched from the same place at checkout.
        git("config", "remote.origin.url", f"https://github.com/zuujis-cc0/polyhaven-{repo}")
        git("config", "remote.origin.promisor", "true")
        git("config", "remote.origin.partialclonefilter", "blob:none")
        git("checkout", "-q", commit, "--", *paths)


scans()


def model(path, at, scale=1.0, turn=0.0, only="", lie=(0, 0, 0)):
    """A scanned object standing at `at`, in its real size times `scale`. `only`: parts whose name has this in it."""
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=str(next(scan(path).glob("*.gltf"))))
    new = [o for o in bpy.data.objects if o not in before]
    bpy.context.view_layer.update()
    parts = [o for o in new if o.type == "MESH" and only in o.name]
    tilt = Euler(lie).to_matrix().to_4x4()
    for o in parts:
        world = o.matrix_world.copy()
        o.parent = None
        o.matrix_world = tilt @ world
    for o in new:
        if o not in parts:
            bpy.data.objects.remove(o)
    bpy.context.view_layer.update()
    ends = [o.matrix_world @ Vector(c) for o in parts for c in o.bound_box]
    low, high = (Vector(f(v[i] for v in ends) for i in range(3)) for f in (min, max))
    foot = Vector(((low.x + high.x) / 2, (low.y + high.y) / 2, low.z))
    group = empty(at, (0, 0, math.radians(turn)))
    group.scale = [10 * scale] * 3
    for o in parts:
        o.matrix_world = Matrix.Translation(-foot) @ o.matrix_world
        o.parent = group
    return group


def textured(path, tile, turn=0.0, bump=0.1, tint=None, sheen=0.0):
    """A scanned surface: `tile` is how many units one copy of it covers."""
    folder = scan(path)
    m = bpy.data.materials.new(path)
    t = m.node_tree
    bsdf = t.nodes["Principled BSDF"]
    bsdf.inputs["Sheen Weight"].default_value = sheen
    coord, mapping = t.nodes.new("ShaderNodeTexCoord"), t.nodes.new("ShaderNodeMapping")
    mapping.inputs["Scale"].default_value = [1 / tile] * 3
    mapping.inputs["Rotation"].default_value = (0, 0, math.radians(turn))
    t.links.new(coord.outputs["Object"], mapping.inputs["Vector"])

    def picture(kind, data=True):
        n = t.nodes.new("ShaderNodeTexImage")
        n.image = bpy.data.images.load(str(next(folder.glob(f"*_{kind}_*.jpg"))))
        n.projection, n.projection_blend = "BOX", 0.1
        if data:
            n.image.colorspace_settings.name = "Non-Color"
        t.links.new(mapping.outputs["Vector"], n.inputs["Vector"])
        return n.outputs["Color"]
    color = picture("diff", False)
    if tint:
        grey, mix = t.nodes.new("ShaderNodeRGBToBW"), t.nodes.new("ShaderNodeMix")
        mix.data_type, mix.blend_type = "RGBA", "MULTIPLY"
        mix.inputs["Factor"].default_value = 1
        t.links.new(color, grey.inputs[0])
        t.links.new(grey.outputs[0], mix.inputs["A"])
        mix.inputs["B"].default_value = (*tint, 1)
        color = mix.outputs["Result"]
    t.links.new(color, bsdf.inputs["Base Color"])
    t.links.new(picture("rough"), bsdf.inputs["Roughness"])
    b = t.nodes.new("ShaderNodeBump")
    b.inputs["Strength"].default_value, b.inputs["Distance"].default_value = bump, 0.02
    t.links.new(picture("disp"), b.inputs["Height"])
    t.links.new(b.outputs["Normal"], bsdf.inputs["Normal"])
    return m


# ---------------------------------------------------------------- materials

def grainy(m, scale, strength, smudge=0.0):
    """The fine grain of moulded plastic or rolled paint, and with `smudge` an uneven shine, as from fingers."""
    t = m.node_tree
    bsdf = t.nodes["Principled BSDF"]
    coord = t.nodes.new("ShaderNodeTexCoord")
    noise, b = t.nodes.new("ShaderNodeTexNoise"), t.nodes.new("ShaderNodeBump")
    noise.inputs["Scale"].default_value = scale
    b.inputs["Strength"].default_value, b.inputs["Distance"].default_value = strength, 0.01
    t.links.new(coord.outputs["Object"], noise.inputs["Vector"])
    t.links.new(noise.outputs[0], b.inputs["Height"])
    t.links.new(b.outputs["Normal"], bsdf.inputs["Normal"])
    if smudge:
        wide, spread = t.nodes.new("ShaderNodeTexNoise"), t.nodes.new("ShaderNodeMapRange")
        wide.inputs["Scale"].default_value, wide.inputs["Detail"].default_value = 1.6, 6
        base = bsdf.inputs["Roughness"].default_value
        spread.inputs["From Min"].default_value, spread.inputs["From Max"].default_value = 0.35, 0.65
        spread.inputs["To Min"].default_value, spread.inputs["To Max"].default_value = base - smudge, base + smudge
        t.links.new(coord.outputs["Object"], wide.inputs["Vector"])
        t.links.new(wide.outputs[0], spread.inputs["Value"])
        t.links.new(spread.outputs[0], bsdf.inputs["Roughness"])
    return m


# Matt glass, as on most screens: it catches the window and the room as a soft haze.
glass = grainy(material("glass", (0.008, 0.008, 0.009), 0.27, Specular_IOR_Level=0.4), 300, 0.02, 0.03)
black_plastic = grainy(material("black plastic", (0.014, 0.014, 0.016), 0.45), 260, 0.12, 0.08)
graphite = grainy(material("graphite", (0.06, 0.062, 0.068), 0.42, 0.85), 260, 0.1, 0.08)
rubber = material("rubber", (0.013, 0.013, 0.014), 0.6)
white = grainy(material("white plastic", (0.70, 0.69, 0.66), 0.5), 90, 0.15, 0.06)
keycap = grainy(material("keycap", (0.74, 0.73, 0.70), 0.55), 70, 0.2, 0.08)
keycap_dark = grainy(material("dark keycap", (0.27, 0.28, 0.30), 0.55), 70, 0.2, 0.08)
legend = material("legend", (0.09, 0.09, 0.1), 0.6)
legend_light = material("light legend", (0.7, 0.7, 0.68), 0.6)
yellow = grainy(material("yellow glaze", (0.83, 0.42, 0.02), 0.2, Coat_Weight=0.4), 2.2, 0.5, 0.05)
coffee = material("coffee", (0.03, 0.012, 0.005), 0.06)
paint = grainy(material("wall", (0.60, 0.585, 0.55), 0.85), 14, 0.35)
paper = material("paper", (0.78, 0.75, 0.68), 0.9)
oak = textured("textures-wood-2/oak_veneer_01/2k", 8, 90, 0.25)
felt = textured("textures-textiles-and-leather/caban/2k", 2.6, 0, 0.6, (0.17, 0.19, 0.22), 0.15)

# ---------------------------------------------------------------- the room

box((26, 8.4, 0.3), (0, 0.1, -0.15), oak, 0.03)
box((60, 0.2, 40), (0, 4.75, 0), paint)
box((7.6, 1.9, 0.22), (4.1, 3.7, 5.05), oak, 0.02)   # a shelf

x = 1.15
for w, d, h, color in [(0.24, 1.5, 2.2, (0.13, 0.2, 0.26)), (0.33, 1.6, 2.4, (0.62, 0.55, 0.42)),
                       (0.18, 1.4, 2.0, (0.45, 0.12, 0.07)), (0.28, 1.5, 2.3, (0.05, 0.06, 0.07)),
                       (0.36, 1.6, 2.1, (0.20, 0.27, 0.2)), (0.22, 1.45, 2.25, (0.7, 0.66, 0.58))]:
    cover = grainy(material("cover", color, 0.7), 60, 0.3)
    box((w, d, h), (x + w / 2, 3.65, 5.16 + h / 2), cover, 0.025)
    box((w - 0.06, d - 0.03, h - 0.08), (x + w / 2, 3.68, 5.16 + h / 2), paper)
    x += w + 0.012
model("models-decor-and-art/ceramic_vase_01/1k", (3.9, 3.6, 5.16), 0.62)
model("models-nature-5/potted_plant_04/2k", (5.6, 3.5, 5.16), 1.0, 40)

# ---------------------------------------------------------------- the screens

# Main screen: 27 inch, 597 x 336 mm.
main = empty((-2.45, 1.0, 2.85), (math.radians(-2), 0, math.radians(5)))
slab(6.14, 3.55, 0.16, 0.07, (0, 0.09, -0.02), black_plastic, 0.02, main, (math.pi / 2, 0, 0))
slab(3.4, 2.2, 0.35, 0.3, (0, 0.3, 0), graphite, 0.08, main, (math.pi / 2, 0, 0))
screen(5.97, 3.36, 0.07, main, mac, 0.9, True)
box((0.62, 0.14, 2.6), (-2.5, 1.62, 1.35), graphite, 0.04, rot=(0, 0, math.radians(5)))
slab(2.5, 1.9, 0.09, 0.14, (-2.5, 1.3, 0.045), graphite, 0.025, rot=(0, 0, math.radians(5)))

# XENEON EDGE: 14.5 inch, 32:9, standing on its short side on a small foot. Screen 95.6 x 340 mm.
edge = empty((1.72, 0.45, 2.12), (math.radians(-4), 0, math.radians(-7)))
slab(1.2, 3.72, 0.2, 0.09, (0, 0.11, 0), black_plastic, 0.03, edge, (math.pi / 2, 0, 0))
edge_corners = screen(0.956, 3.4, 0.11, edge, root / "docs/images/dashboard.png", 0.9, False)
box((0.5, 0.08, 1.7), (1.78, 0.85, 0.86), graphite, 0.03, rot=(math.radians(4), 0, math.radians(-7)))
slab(1.35, 1.15, 0.08, 0.12, (1.74, 0.6, 0.04), graphite, 0.025, rot=(0, 0, math.radians(-7)))


def cable(points, thick=0.03):
    c = bpy.data.curves.new("cable", "CURVE")
    c.dimensions, c.bevel_depth, c.bevel_resolution, c.resolution_u = "3D", thick, 6, 24
    s = c.splines.new("NURBS")
    s.points.add(len(points) - 1)
    for p, at in zip(s.points, points):
        p.co = (*at, 1)
    s.use_endpoint_u, s.order_u = True, 4
    c.materials.append(rubber)
    scene.collection.objects.link(bpy.data.objects.new("cable", c))


cable([(1.8, 0.62, 1.2), (1.85, 1.2, 1.1), (1.7, 1.6, 0.25), (1.2, 1.9, 0.03), (0.5, 2.0, 0.03), (0.1, 2.6, 0.03),
       (0.9, 3.4, 0.03), (0.7, 4.1, 0.03), (0.6, 4.5, 0.03), (0.6, 4.5, -2)])
cable([(1.95, 0.62, 1.0), (2.1, 1.3, 0.9), (2.2, 1.7, 0.1), (2.0, 2.4, 0.03), (1.2, 2.7, 0.03), (1.0, 3.6, 0.03),
       (1.3, 4.1, 0.03), (1.2, 4.48, 0.03), (1.2, 4.5, -2)], 0.022)
cable([(-2.3, 1.6, 2.0), (-2.2, 2.0, 1.4), (-2.0, 2.4, 0.1), (-1.2, 2.9, 0.03), (-0.4, 3.2, 0.03), (0.2, 4.1, 0.03),
       (0.3, 4.48, 0.03), (0.3, 4.5, -2)], 0.035)

# ---------------------------------------------------------------- mat, keyboard, mouse

slab(8.2, 2.7, 0.03, 0.14, (-1.75, -1.6, 0.015), felt, 0.01, rot=(0, 0, math.radians(-0.6)))
board = empty((-2.35, -1.4, 0.11), (math.radians(4), 0, math.radians(1.6)))
slab(3.15, 1.24, 0.15, 0.1, (0, 0, 0), white, 0.03, board)


def key(w, at, mat, text, color):
    """A keycap: narrower at the top, with its letter in the corner."""
    o = slab(w, 0.205, 0.11, 0.025, at, mat, 0.016, board)
    for v in o.data.vertices:
        if v.co.z > 0:
            v.co.x *= (w - 0.05) / w
            v.co.y = v.co.y * 0.78 + 0.008
    c = bpy.data.curves.new("legend", "FONT")
    c.body, c.size, c.align_x, c.align_y = text, 0.075 if len(text) == 1 else 0.05, "CENTER", "CENTER"
    c.materials.append(color)
    t = bpy.data.objects.new("legend", c)
    scene.collection.objects.link(t)
    t.location, t.parent = (at[0], at[1] + 0.008, at[2] + 0.0565), board


rows = [(["esc", *"1234567890-=", "delete"], [1] * 13 + [1.6]),
        (["tab", *"QWERTYUIOP[]", "\\"], [1.5] + [1] * 12 + [1.1]),
        (["caps", *"ASDFGHJKL;'", "return"], [1.8] + [1] * 11 + [1.8]),
        (["shift", *"ZXCVBNM,./", "shift"], [2.3] + [1] * 10 + [2.3]),
        (["ctrl", "opt", "cmd", "", "cmd", "opt", "<", "v", ">"], [1.2, 1.2, 1.4, 5.2, 1.4, 1.1, 1.05, 1.05, 1])]
for r, (names, row) in enumerate(rows):
    unit, x = 2.95 / sum(row), -1.475
    for i, (name, w) in enumerate(zip(names, row)):
        dark = r > 0 and (i == 0 or i == len(row) - 1) or (r == 4 and i != 3)
        accent = r == 0 and i == 0
        key(w * unit - 0.018, (x + w * unit / 2, 0.45 - r * 0.225, 0.115), yellow if accent else
            keycap_dark if dark else keycap, name, legend_light if dark else legend)
        x += w * unit
cable([(-3.3, -0.8, 0.12), (-3.4, -0.45, 0.04), (-4.2, -0.25, 0.03), (-4.4, 0.8, 0.03), (-4.4, 2.2, 0.03),
       (-4.2, 4.1, 0.03), (-4.2, 4.48, 0.03), (-4.2, 4.5, -2)], 0.028)


def mouse(at, turn):
    group = empty(at, (0, 0, math.radians(turn)))
    verts, faces, rings, steps = [], [], 20, 64
    for j in range(rings + 1):
        up = j / rings * math.pi / 2
        for i in range(steps):
            a = 2 * math.pi * i / steps
            c, s = math.cos(a), math.sin(a)
            flat = max(0.0, math.cos(up)) ** 0.55
            px = 0.31 * abs(c) ** 0.8 * math.copysign(1, c) * flat * (1 - 0.06 * math.cos(2 * a))
            py = 0.57 * abs(s) ** 0.85 * math.copysign(1, s) * flat
            verts.append((px, py, 0.02 + (0.36 - 0.09 * (py / 0.57) - 0.08 * (py / 0.57) ** 2) * math.sin(up) ** 0.9))
    faces = [(j * steps + i, j * steps + (i + 1) % steps, (j + 1) * steps + (i + 1) % steps, (j + 1) * steps + i)
             for j in range(rings) for i in range(steps)]
    me = bpy.data.meshes.new("mouse")
    me.from_pydata(verts, [], faces)
    o = bpy.data.objects.new("mouse", me)
    scene.collection.objects.link(o)
    finish(o, white, parent=group)
    bpy.ops.mesh.primitive_cylinder_add(radius=0.1, depth=0.06, location=(0, 0.32, 0.225),
                                                rotation=(0, math.pi / 2, 0))
    finish(bpy.context.object, rubber, 0.015, group)


mouse((0.75, -1.65, 0.03), 8)

# ---------------------------------------------------------------- everyday things

mug_at = (3.2, -0.35, 0)
lathe([(0, 0.02), (0.34, 0.0), (0.385, 0.03), (0.4, 0.1), (0.405, 0.5), (0.4, 0.88), (0.392, 0.905), (0.375, 0.905),
       (0.365, 0.88), (0.36, 0.1), (0, 0.08)], mug_at, yellow)
lathe([(0, 0.74), (0.364, 0.74)], mug_at, coffee)
handle = bpy.data.curves.new("handle", "CURVE")
handle.dimensions, handle.bevel_depth, handle.bevel_resolution, handle.resolution_u = "3D", 0.05, 8, 24
s = handle.splines.new("NURBS")
s.points.add(5)
for p, (px, pz) in zip(s.points, [(0.36, 0.72), (0.6, 0.76), (0.72, 0.62), (0.7, 0.36), (0.58, 0.22), (0.36, 0.24)]):
    p.co = (px, 0, pz, 1)
s.use_endpoint_u, s.order_u = True, 4
handle.materials.append(yellow)
o = bpy.data.objects.new("handle", handle)
scene.collection.objects.link(o)
o.location, o.rotation_euler = mug_at, (0, 0, -0.45)

model("models-nature-5/potted_plant_02/2k", (4.35, 2.3, 0), 0.46, 150)
model("models-office-and-stationery/binder_notebook/2k", (3.75, -2.15, 0), 1.0, 254, "closed")
model("models-office-and-stationery/stationery_supplies/2k", (3.7, -2.0, 0.25), 1.0, 55, "pen_fancy")
cup = (3.05, 1.55, 0)
model("models-office-and-stationery/stationery_supplies/2k", cup, 1.0, 0, "pencilcup")
for name, lean, turn in [("pencil_new_a", 12, 20), ("pencil_used", -10, 130), ("pen_blue", 9, 250),
                         ("pen_red", -13, -30)]:
    # Lying along x in the scan: stood up in the cup, each against its own side of the rim.
    side = math.radians(turn) if lean > 0 else math.radians(turn + 180)
    model("models-office-and-stationery/stationery_supplies/2k",
          (cup[0] + 0.27 * math.cos(side), cup[1] + 0.27 * math.sin(side), 0.12), 1.0, turn, name,
          (0, math.radians(90 + lean), 0))
note = material("note", (0.85, 0.66, 0.12), 0.85)
box((0.76, 0.76, 0.12), (2.35, -1.55, 0.06), note, 0.004, rot=(0, 0, math.radians(14)))

# ---------------------------------------------------------------- light and camera

room = bpy.data.worlds.new("room")
scene.world = room
t = room.node_tree
back = t.nodes["Background"]
sky, turnaround, coord = (t.nodes.new(f"ShaderNode{n}") for n in ("TexEnvironment", "Mapping", "TexCoord"))
sky.image = bpy.data.images.load(str(scan("hdris-interiors/reading_room/reading_room_2k.hdr")))
turnaround.inputs["Rotation"].default_value = (0, 0, math.radians(200))
t.links.new(coord.outputs["Generated"], turnaround.inputs["Vector"])
t.links.new(turnaround.outputs["Vector"], sky.inputs["Vector"])
t.links.new(sky.outputs["Color"], back.inputs["Color"])
back.inputs["Strength"].default_value = 1.3

# Afternoon sun through a window on the left, out of the picture: its frame throws the shadows on the wall.
sun = bpy.data.lights.new("sun", "SUN")
sun.energy, sun.color, sun.angle = 9.0, (1.0, 0.83, 0.64), math.radians(1.1)
o = bpy.data.objects.new("sun", sun)
scene.collection.objects.link(o)
way = Vector((1, 0.55, -0.36))
o.rotation_euler = way.to_track_quat("-Z", "Y").to_euler()
aim = Vector((2.6, 4.65, 2.9))
at = aim + way * ((-9 - aim.x) / way.x)
half_y, half_z, bar = 2.7, 3.0, 0.16
for size, pos in [((0.3, 30, 20), (0, 0, half_z + 10)), ((0.3, 30, 20), (0, 0, -half_z - 10)),
                  ((0.3, 20, 6), (0, half_y + 10, 0)), ((0.3, 20, 6), (0, -half_y - 10, 0)),
                  ((0.2, bar, 6), (0, 0, 0)), ((0.2, 5.4, bar), (0, 0, 0.7))]:
    frame = box(size, at + Vector(pos), paint)
    frame.visible_camera = False
model("models-nature-5/potted_plant_01/2k", at + Vector((-1.5, 1.2, -4.2)), 0.6, 30)   # leaf shadows

d = bpy.data.lights.new("window", "AREA")
d.shape, d.size, d.size_y, d.energy, d.color = "RECTANGLE", 5.4, 6, 900, (0.86, 0.93, 1.0)
o = bpy.data.objects.new("window", d)
scene.collection.objects.link(o)
o.location = at + Vector((0.4, 0, 0))
o.rotation_euler = (Vector((0, 0, 1)) - o.location).to_track_quat("-Z", "Y").to_euler()

cam = bpy.data.objects.new("camera", bpy.data.cameras.new("camera"))
scene.collection.objects.link(cam)
scene.camera = cam
# Someone who sits at the desk and looks over to the EDGE: held by hand, so not quite level, and only the EDGE is sharp.
cam.location = (-1.35, -8.6, 4.15)
target = Vector((1.25, 0.45, 1.86))
cam.rotation_euler = ((target - cam.location).to_track_quat("-Z", "Y").to_matrix()
                      @ Matrix.Rotation(math.radians(-0.7), 3, "Z")).to_euler()
cam.data.lens = 44
cam.data.dof.use_dof = True
cam.data.dof.focus_distance = (edge.location - cam.location).dot((target - cam.location).normalized())
cam.data.dof.aperture_fstop = 0.38
cam.data.dof.aperture_blades = 9

r = scene.render
r.engine = "CYCLES"
r.resolution_x, r.resolution_y = W, H
r.resolution_percentage = 60 if draft else 100
scene.cycles.samples = 32 if draft else 128
scene.cycles.use_denoising = True
scene.cycles.max_bounces = 6
scene.view_settings.view_transform = "AgX"
scene.view_settings.look = "AgX - Medium High Contrast"
scene.view_settings.exposure = 0.6
raw = pathlib.Path(bpy.app.tempdir) / "desk.png"
r.filepath = str(raw)
bpy.context.view_layer.update()
bpy.ops.render.render(write_still=True)


def corners(group, points):
    """Clockwise from the top left, as parts of the picture's width and height."""
    out = []
    for p in points:
        v = world_to_camera_view(scene, cam, group.matrix_world @ p)
        out.append([round(v.x, 6), round(1 - v.y, 6)])
    return out


import numpy as np
from PIL import Image

photo = np.asarray(Image.open(raw).convert("RGB"), dtype=np.float32)
rows, columns = np.ogrid[-1:1:photo.shape[0] * 1j, -1:1:photo.shape[1] * 1j]
photo = photo * (1 - 0.09 * (rows ** 2 + columns ** 2))[..., None]   # a lens is a little darker in the corners
photo += np.random.default_rng(4).normal(0, 1.6, photo.shape[:2])[..., None]   # and a sensor has some grain
picture = Image.fromarray(np.rint(photo).clip(0, 255).astype(np.uint8))
folder = pathlib.Path(tempfile.gettempdir()) if draft else here
picture.save(folder / "desk.jpg", quality=93, subsampling=0)
(folder / "desk.json").write_text(json.dumps({"screen": corners(edge, edge_corners)}) + "\n")
print(folder / "desk.jpg")
