"""Generates the game's models (models/heroes/<shape>.glb, models/units/*.glb) from code.

Run with Blender, from the project folder:

    blender --background --python tools/blender/models.py -- export models
    blender --background --python tools/blender/models.py -- sheet <folder>   # preview renders

Add model names after the folder to build only those (e.g. "tank minion").

Conventions the game relies on (see Unit.add_model):
  * A model faces +Y here, which is -Z (forward) in Godot. Feet stand on Z = 0.
  * Every animated piece is its own object, with its origin at the pivot it
    turns about: LegL / LegR / ArmL / ArmR swing while walking, the rest
    (Megaphone, Halo, Shield...) are moved by Hero._anim.
  * Materials are matched by name: "team*" is repainted in the team colour and
    "accent*" in the hero's accent colour ("_light" / "_dark" are shades), and
    any name containing "glow" is made emissive. Other colours are kept.
"""
import math
import os
import sys

import bmesh
import bpy
from mathutils import Euler, Matrix, Vector

# --- Colours (sRGB, as in Tune) ----------------------------------------------------

TEAMS = [(0.25, 0.55, 1.0), (1.0, 0.32, 0.25)]
ACCENTS = {
	"caster": (1.0, 0.75, 0.2),
	"tank": (0.75, 0.75, 0.8),
	"sniper": (0.6, 1.0, 0.5),
	"healer": (0.5, 1.0, 0.9),
	"skirmisher": (0.75, 0.45, 1.0),
	"drummer": (1.0, 0.5, 0.3),
	"warden": (1.0, 0.55, 0.75),
	"wraith": (1.0, 0.35, 0.85),
	"monster_small": (0.42, 0.5, 0.3),
	"monster_big": (0.5, 0.36, 0.62),
}
# name: (r, g, b, roughness, metallic)
PAL = {
	"skin": (0.94, 0.74, 0.58, 0.7, 0.0),
	"pale": (0.84, 0.86, 0.95, 0.6, 0.0),
	"dark": (0.1, 0.1, 0.13, 0.6, 0.0),
	"cloth": (0.2, 0.21, 0.27, 0.8, 0.0),
	"leather": (0.36, 0.23, 0.15, 0.7, 0.0),
	"wood": (0.52, 0.35, 0.2, 0.7, 0.0),
	"metal": (0.7, 0.72, 0.78, 0.35, 0.4),
	"gold": (0.96, 0.76, 0.3, 0.35, 0.4),
	"white": (0.95, 0.93, 0.86, 0.6, 0.0),
	"eye_glow": (1.0, 0.95, 0.7, 0.5, 0.0),
	"stone": (0.58, 0.58, 0.62, 0.85, 0.0),
	"stone_dark": (0.44, 0.44, 0.49, 0.85, 0.0),
}

variant = ""       # material suffix, so a preview sheet can hold every hero at once
team_rgb = TEAMS[0]
accent_rgb = (1.0, 1.0, 1.0)


def _lin(c: float) -> float:
	return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def _shade(rgb, name: str):
	if name.endswith("_light"):
		return tuple(c + (1.0 - c) * (0.25 if name.startswith("team") else 0.4) for c in rgb)
	if name.endswith("_dark"):
		return tuple(c * 0.7 for c in rgb)
	return rgb


def get_mat(name: str):
	tinted = name.startswith("team") or name.startswith("accent")
	key = name + variant if tinted else name
	mat = bpy.data.materials.get(key)
	if mat is not None:
		return mat
	mat = bpy.data.materials.new(key)
	try:
		mat.use_nodes = True
	except Exception:
		pass
	rough, metal = 0.6, 0.0
	if name.startswith("team"):
		rgb = _shade(team_rgb, name)
	elif name.startswith("accent"):
		rgb = _shade(accent_rgb, name.replace("_glow", ""))
		rough = 0.45
	else:
		rgb = PAL[name][:3]
		rough, metal = PAL[name][3], PAL[name][4]
	col = (_lin(rgb[0]), _lin(rgb[1]), _lin(rgb[2]), 1.0)
	bsdf = next(n for n in mat.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
	bsdf.inputs["Base Color"].default_value = col
	bsdf.inputs["Roughness"].default_value = rough
	bsdf.inputs["Metallic"].default_value = metal
	if "glow" in name:
		bsdf.inputs["Emission Color"].default_value = col
		bsdf.inputs["Emission Strength"].default_value = 2.5
	return mat


# --- Geometry helpers --------------------------------------------------------------

def M(loc=(0, 0, 0), rot=(0, 0, 0), scale=1.0, axis=None) -> Matrix:
	"""Transform for a primitive. `axis` points the primitive's +Z along a direction."""
	if isinstance(scale, (int, float)):
		scale = (scale, scale, scale)
	if axis is not None:
		r = Vector((0, 0, 1)).rotation_difference(Vector(axis).normalized()).to_matrix().to_4x4()
	else:
		r = Euler([math.radians(a) for a in rot]).to_matrix().to_4x4()
	return Matrix.Translation(Vector(loc)) @ r @ Matrix.Diagonal((scale[0], scale[1], scale[2], 1.0))


class Part:
	"""One object of a model: primitives are added in model space, and the
	object's origin ends up at `pivot`."""

	def __init__(self, name: str, pivot=(0, 0, 0)):
		self.name = name
		self.pivot = Vector(pivot)
		self.bm = bmesh.new()
		self.mats = []

	def _slot(self, mat: str) -> int:
		if mat not in self.mats:
			self.mats.append(mat)
		return self.mats.index(mat)

	def _add(self, tmp, mat, mat2=None, **kw):
		a = self._slot(mat)
		b = self._slot(mat2) if mat2 else a
		for f in tmp.faces:  # before recalc_face_normals, which uses the tags itself
			f.material_index = b if f.tag else a
			f.smooth = True
		bmesh.ops.transform(tmp, matrix=M(**kw), verts=tmp.verts)
		bmesh.ops.recalc_face_normals(tmp, faces=tmp.faces)
		me = bpy.data.meshes.new("tmp")
		tmp.to_mesh(me)
		tmp.free()
		self.bm.from_mesh(me)
		bpy.data.meshes.remove(me)

	def sphere(self, r, loc, mat, seg=16, rings=10, **kw):
		tmp = bmesh.new()
		bmesh.ops.create_uvsphere(tmp, u_segments=seg, v_segments=rings, radius=r)
		self._add(tmp, mat, loc=loc, **kw)

	def ico(self, r, loc, mat, sub=1, **kw):
		"""A faceted ball (an icosahedron at sub=1): gems."""
		tmp = bmesh.new()
		bmesh.ops.create_icosphere(tmp, subdivisions=sub, radius=r)
		self._add(tmp, mat, loc=loc, **kw)

	def box(self, size, loc, mat, bevel=0.0, **kw):
		tmp = bmesh.new()
		bmesh.ops.create_cube(tmp, size=1.0)
		bmesh.ops.scale(tmp, vec=Vector(size), verts=tmp.verts)
		if bevel > 0.0:
			bmesh.ops.bevel(tmp, geom=tmp.edges[:], offset=bevel, segments=2, affect="EDGES", profile=0.5)
		self._add(tmp, mat, loc=loc, **kw)

	def cyl(self, r1, r2, h, loc, mat, seg=16, **kw):
		"""Cylinder / cone along Z, centred: r1 at the bottom, r2 at the top."""
		tmp = bmesh.new()
		bmesh.ops.create_cone(tmp, cap_ends=True, cap_tris=False, segments=seg, radius1=r1, radius2=r2, depth=h)
		self._add(tmp, mat, loc=loc, **kw)

	def lathe(self, prof, mat, seg=20, split=None, mat2=None, **kw):
		"""Spins a profile of (radius, z) points around Z. Faces from profile
		point `split` on take `mat2` (the inside of a horn, say)."""
		tmp = bmesh.new()
		rings = []
		for r, z in prof:
			if r < 1e-5:
				rings.append([tmp.verts.new((0, 0, z))])
			else:
				rings.append([tmp.verts.new((r * math.cos(math.tau * k / seg), r * math.sin(math.tau * k / seg), z)) for k in range(seg)])
		for i in range(len(prof) - 1):
			a, b = rings[i], rings[i + 1]
			if len(a) == 1 and len(b) == 1:
				continue
			for k in range(seg):
				k2 = (k + 1) % seg
				if len(a) == 1:
					f = tmp.faces.new((a[0], b[k], b[k2]))
				elif len(b) == 1:
					f = tmp.faces.new((a[k], a[k2], b[0]))
				else:
					f = tmp.faces.new((a[k], a[k2], b[k2], b[k]))
				f.tag = split is not None and i >= split
		for ring in (rings[0], rings[-1]):
			if len(ring) > 1:
				tmp.faces.new(ring)
		self._add(tmp, mat, mat2, **kw)

	def torus(self, big, small, loc, mat, seg=24, ring=8, **kw):
		tmp = bmesh.new()
		rows = []
		for i in range(seg):
			a = math.tau * i / seg
			rows.append([tmp.verts.new(((big + small * math.cos(math.tau * j / ring)) * math.cos(a), (big + small * math.cos(math.tau * j / ring)) * math.sin(a), small * math.sin(math.tau * j / ring))) for j in range(ring)])
		for i in range(seg):
			for j in range(ring):
				i2, j2 = (i + 1) % seg, (j + 1) % ring
				tmp.faces.new((rows[i][j], rows[i2][j], rows[i2][j2], rows[i][j2]))
		self._add(tmp, mat, loc=loc, **kw)

	def tube(self, pts, radii, mat, seg=10, ends=True):
		"""A round tube through the points, with a radius per point. `ends`
		rounds both ends off with a ball."""
		pts = [Vector(p) for p in pts]
		n = len(pts)
		if isinstance(radii, (int, float)):
			radii = [radii] * n
		radii = [max(r, 0.012) for r in radii]
		tans = [(pts[min(i + 1, n - 1)] - pts[max(i - 1, 0)]).normalized() for i in range(n)]
		ref = Vector((0, 0, 1)) if abs(tans[0].z) < 0.9 else Vector((1, 0, 0))
		nrm = tans[0].cross(ref).normalized()
		tmp = bmesh.new()
		rings = []
		for i in range(n):
			if i > 0:
				nrm = (tans[i - 1].rotation_difference(tans[i]) @ nrm).normalized()
			bi = tans[i].cross(nrm).normalized()
			rings.append([tmp.verts.new(pts[i] + (nrm * math.cos(math.tau * k / seg) + bi * math.sin(math.tau * k / seg)) * radii[i]) for k in range(seg)])
		for i in range(n - 1):
			for k in range(seg):
				k2 = (k + 1) % seg
				tmp.faces.new((rings[i][k], rings[i][k2], rings[i + 1][k2], rings[i + 1][k]))
		tmp.faces.new(rings[0])
		tmp.faces.new(rings[-1])
		self._add(tmp, mat)
		if ends:
			for i in (0, n - 1):
				if radii[i] > 0.05:
					self.sphere(radii[i], pts[i], mat, seg=seg, rings=max(6, seg // 2))

	def hull(self, pts, mat, **kw):
		"""Convex solid around the points: blades, shards, ears."""
		tmp = bmesh.new()
		for p in pts:
			tmp.verts.new(p)
		bmesh.ops.convex_hull(tmp, input=tmp.verts[:])
		self._add(tmp, mat, **kw)

	def plate(self, outline, thick, mat, bevel=0.0, **kw):
		"""A flat slab: the (x, z) outline, `thick` deep along Y."""
		tmp = bmesh.new()
		front = [tmp.verts.new((x, thick * 0.5, z)) for x, z in outline]
		back = [tmp.verts.new((x, -thick * 0.5, z)) for x, z in outline]
		tmp.faces.new(front)
		tmp.faces.new(back[::-1])
		n = len(outline)
		for i in range(n):
			j = (i + 1) % n
			tmp.faces.new((front[i], back[i], back[j], front[j]))
		if bevel > 0.0:
			bmesh.ops.bevel(tmp, geom=tmp.edges[:], offset=bevel, segments=2, affect="EDGES", profile=0.5)
		self._add(tmp, mat, **kw)

	def finish(self, offset=Vector((0, 0, 0)), prefix=""):
		bmesh.ops.translate(self.bm, verts=self.bm.verts, vec=-self.pivot)
		me = bpy.data.meshes.new(prefix + self.name)
		self.bm.to_mesh(me)
		self.bm.free()
		for m in self.mats:
			me.materials.append(get_mat(m))
		me.set_sharp_from_angle(angle=math.radians(40.0))
		ob = bpy.data.objects.new(prefix + self.name, me)
		ob.location = self.pivot + offset
		bpy.context.scene.collection.objects.link(ob)
		return ob


def eyes(p: Part, c, r, mat="dark", spread=0.16, up=0.03, size=0.065):
	"""Two eyes on the +Y face of a head ball at `c` with radius `r`."""
	for s in (-1, 1):
		x = s * spread
		y = math.sqrt(max(r * r - x * x - up * up, 0.0))
		p.sphere(size, (c[0] + x, c[1] + y - size * 0.25, c[2] + up), mat, seg=8, rings=6, scale=(1.0, 0.6, 1.3))


def leg(name, s, x, hip_z, r1, r2, mat, shoe_mat, shoe=(0.2, 0.33, 0.15), y=0.0) -> Part:
	p = Part(name, (s * x, y, hip_z))
	p.tube([(s * x, y, hip_z), (s * x, y, shoe[2] * 1.3)], [r1, r2], mat)
	p.sphere(1.0, (s * x, y + shoe[1] * 0.3, shoe[2]), shoe_mat, scale=shoe)
	return p


# --- Heroes ------------------------------------------------------------------------

def caster():
	"""Roarer: a hype man with a mohawk, a scarf and a megaphone."""
	body = Part("Body")
	body.lathe([(0, 0.88), (0.4, 0.92), (0.47, 1.3), (0.54, 1.8), (0.5, 2.03), (0.22, 2.14), (0, 2.14)], "team", scale=(1, 0.76, 1))
	body.torus(0.43, 0.07, (0, 0, 0.98), "leather", scale=(1, 0.76, 1))
	body.box((0.16, 0.06, 0.14), (0, 0.33, 0.98), "gold", bevel=0.02)
	# Jacket trim down the front and a number-less jersey stripe.
	body.box((0.1, 0.06, 0.95), (0, 0.38, 1.55), "team_light", bevel=0.02, rot=(4, 0, 0))
	# Scarf.
	body.torus(0.3, 0.13, (0, 0, 2.13), "accent", ring=10)
	body.box((0.24, 0.09, 0.6), (0.2, -0.36, 1.82), "accent", bevel=0.03, rot=(-8, 0, 6))
	body.box((0.24, 0.05, 0.1), (0.2, -0.4, 1.56), "accent_light", bevel=0.02, rot=(-8, 0, 6))
	# Head, yelling.
	hc = (0, 0.03, 2.56)
	body.sphere(0.44, hc, "skin", seg=20, rings=12)
	eyes(body, hc, 0.44, up=0.1)
	body.sphere(1.0, (0, 0.42, 2.42), "dark", seg=10, rings=6, scale=(0.15, 0.07, 0.12))
	for s in (-1, 1):
		body.sphere(0.1, (s * 0.44, 0.03, 2.55), "skin", seg=8, rings=6, scale=(0.5, 1, 1.2))
		body.box((0.2, 0.05, 0.05), (s * 0.17, 0.4, 2.77), "dark", rot=(0, s * 14, 0))
	for i, a in enumerate((-50, -22, 6, 34, 62, 90)):
		d = Vector((0, -math.sin(math.radians(a)), math.cos(math.radians(a))))
		h = 0.5 - abs(i - 2) * 0.05
		body.cyl(0.15, 0.0, h, Vector(hc) + d * (0.4 + h * 0.5), "accent", seg=8, axis=d, scale=(0.6, 1, 1))
	# Right arm holds the megaphone up.
	body.tube([(0.52, 0, 1.95), (0.66, 0.22, 1.58), (0.36, 0.6, 1.92)], [0.17, 0.15, 0.13], "team")
	body.sphere(0.15, (0.34, 0.63, 1.97), "skin", seg=10, rings=6)

	horn = Part("Megaphone", (0.34, 0.5, 2.22))
	aim = (0, 1, 0.16)
	horn.lathe([(0, -0.03), (0.09, 0.0), (0.11, 0.3), (0.42, 1.0), (0.48, 1.02), (0.48, 1.08), (0.4, 1.08), (0.09, 0.5), (0, 0.5)], "accent", seg=20, split=6, mat2="dark", loc=horn.pivot, axis=aim)
	horn.torus(0.48, 0.035, horn.pivot + Vector(aim).normalized() * 1.05, "white", axis=aim)
	horn.torus(0.115, 0.03, horn.pivot + Vector(aim).normalized() * 0.3, "white", seg=12, ring=6, axis=aim)
	horn.box((0.09, 0.12, 0.3), horn.pivot + Vector((0, 0.16, -0.2)), "cloth", bevel=0.02)

	arm = Part("ArmL", (-0.55, 0, 1.95))
	arm.tube([(-0.55, 0, 1.95), (-0.68, 0.02, 1.5), (-0.66, 0.1, 1.15)], [0.17, 0.15, 0.13], "team")
	arm.sphere(0.16, (-0.66, 0.12, 1.06), "skin", seg=10, rings=6)
	legs = [leg("Leg" + n, s, 0.23, 1.0, 0.2, 0.16, "cloth", "accent_dark") for n, s in (("L", -1), ("R", 1))]
	return [body, horn, arm] + legs


def tank():
	"""Bruiser: a wall of a brawler with horned helm and huge gauntlets."""
	body = Part("Body")
	body.lathe([(0, 0.68), (0.58, 0.74), (0.72, 1.2), (0.98, 1.9), (0.94, 2.22), (0.5, 2.44), (0, 2.46)], "team", seg=24, scale=(1, 0.72, 1))
	body.torus(0.63, 0.12, (0, 0, 0.92), "leather", scale=(1, 0.74, 1))
	body.box((0.3, 0.1, 0.26), (0, 0.5, 0.92), "accent", bevel=0.04)
	# Chest harness.
	body.sphere(1.0, (0, 0.5, 1.95), "accent_dark", scale=(0.62, 0.28, 0.4))
	body.sphere(0.14, (0, 0.76, 1.95), "gold", seg=10, rings=6, scale=(1, 0.6, 1))
	for s in (-1, 1):
		body.sphere(0.5, (s * 0.98, 0, 2.28), "accent", scale=(1, 1, 0.78))
		body.cyl(0.14, 0.0, 0.42, (s * 1.12, 0, 2.72), "white", seg=8, axis=(s * 0.4, 0, 1))
		body.torus(0.5, 0.05, (s * 0.98, 0, 2.2), "accent_dark", ring=6, scale=(1, 1, 0.78))
	# Head sunk between the shoulders.
	hc = (0, 0.14, 2.62)
	body.sphere(0.36, hc, "skin", seg=16, rings=10)
	body.sphere(0.4, (0, 0.1, 2.72), "accent", scale=(1, 1, 0.72))
	body.box((0.42, 0.08, 0.09), (0, 0.46, 2.66), "dark", bevel=0.02)
	eyes(body, hc, 0.36, mat="eye_glow", spread=0.13, up=0.02, size=0.05)
	body.box((0.34, 0.16, 0.16), (0, 0.4, 2.42), "skin", bevel=0.05)
	for s in (-1, 1):
		body.tube([(s * 0.34, 0.1, 2.8), (s * 0.6, 0.12, 2.9), (s * 0.72, 0.16, 3.15)], [0.11, 0.09, 0.015], "white", seg=8, ends=False)

	parts = [body]
	for n, s in (("L", -1), ("R", 1)):
		arm = Part("Arm" + n, (s * 1.0, 0, 2.2))
		arm.tube([(s * 1.0, 0, 2.2), (s * 1.2, 0, 1.75), (s * 1.22, 0.06, 1.4)], [0.26, 0.25, 0.24], "skin", seg=12)
		arm.box((0.66, 0.68, 0.74), (s * 1.22, 0.08, 1.02), "accent", bevel=0.1)
		arm.torus(0.34, 0.08, (s * 1.22, 0.08, 1.42), "accent_dark", seg=16, ring=6)
		for k in (-1, 0, 1):
			arm.sphere(0.1, (s * 1.22 + k * 0.2, 0.42, 0.8), "gold", seg=8, rings=6)
		arm.box((0.5, 0.1, 0.2), (s * 1.22, 0.42, 1.12), "accent_dark", bevel=0.03)
		parts.append(arm)
		parts.append(leg("Leg" + n, s, 0.36, 0.85, 0.28, 0.24, "cloth", "metal", shoe=(0.27, 0.4, 0.2)))
	return parts


def sniper():
	"""Longshot: a slim hooded marksman with a rifle as long as they are tall."""
	body = Part("Body")
	body.lathe([(0, 1.05), (0.3, 1.1), (0.31, 1.5), (0.4, 2.08), (0.3, 2.28), (0, 2.32)], "team", scale=(1, 0.76, 1))
	body.torus(0.31, 0.06, (0, 0, 1.2), "leather", scale=(1, 0.76, 1))
	body.box((0.18, 0.12, 0.22), (-0.3, 0.12, 1.12), "leather", bevel=0.03)
	# A strap across the chest and a tattered cloak down the back.
	body.torus(0.4, 0.04, (0, 0, 1.75), "leather", rot=(0, 52, 0), scale=(1, 0.74, 1))
	body.plate([(-0.42, 2.24), (0.42, 2.24), (0.66, 0.62), (0.38, 0.78), (0.2, 0.5), (0, 0.74), (-0.22, 0.46), (-0.4, 0.8), (-0.66, 0.6)], 0.07, "team_dark", loc=(0, -0.3, 0), rot=(0, 0, 0))
	body.lathe([(0.24, 2.36), (0.5, 2.16), (0.52, 2.04), (0.42, 2.02)], "accent_dark", scale=(1, 0.8, 1))
	# Hooded head: face in shadow, eyes lit.
	hc = (0, 0.06, 2.62)
	body.sphere(0.34, hc, "cloth", seg=16, rings=10)
	body.lathe([(0, 0.78), (0.14, 0.6), (0.36, 0.3), (0.46, -0.02), (0.42, -0.3), (0.3, -0.46), (0, -0.5)], "accent", loc=(0, -0.08, 2.62), rot=(-14, 0, 0), scale=(1, 1.02, 1))
	eyes(body, hc, 0.34, mat="eye_glow", spread=0.13, up=0.03, size=0.055)
	# Arms: right hand on the grip, left under the barrel.
	body.tube([(0.4, 0, 2.08), (0.56, -0.12, 1.7), (0.42, 0.2, 1.62)], [0.14, 0.12, 0.11], "team")
	body.sphere(0.12, (0.42, 0.24, 1.62), "cloth", seg=8, rings=6)
	body.tube([(-0.4, 0, 2.08), (-0.4, 0.4, 1.74), (0.28, 0.82, 1.66)], [0.14, 0.12, 0.11], "team")
	body.sphere(0.12, (0.32, 0.86, 1.66), "cloth", seg=8, rings=6)

	gun = Part("Rifle", (0.4, 0.3, 1.74))
	g = gun.pivot
	gun.box((0.11, 0.56, 0.24), g + Vector((0, -0.5, -0.05)), "wood", bevel=0.03, rot=(-8, 0, 0))
	gun.box((0.13, 0.8, 0.18), g + Vector((0, 0.15, 0)), "cloth", bevel=0.03)
	gun.box((0.09, 0.12, 0.26), g + Vector((0, -0.08, -0.18)), "cloth", bevel=0.02, rot=(18, 0, 0))
	gun.cyl(0.045, 0.04, 1.6, g + Vector((0, 1.3, 0.02)), "metal", seg=10, axis=(0, 1, 0))
	gun.cyl(0.08, 0.08, 0.22, g + Vector((0, 2.1, 0.02)), "accent", seg=10, axis=(0, 1, 0))
	gun.box((0.1, 0.5, 0.08), g + Vector((0, 0.72, -0.03)), "wood", bevel=0.02)
	gun.cyl(0.075, 0.075, 0.52, g + Vector((0, 0.18, 0.2)), "accent", seg=12, axis=(0, 1, 0))
	gun.cyl(0.095, 0.075, 0.1, g + Vector((0, 0.48, 0.2)), "accent_dark", seg=12, axis=(0, 1, 0))
	gun.sphere(0.07, g + Vector((0, 0.51, 0.2)), "eye_glow", seg=8, rings=6, scale=(1, 0.4, 1))
	for y in (0.02, 0.34):
		gun.box((0.05, 0.05, 0.1), g + Vector((0, y, 0.11)), "metal")

	legs = [leg("Leg" + n, s, 0.17, 1.15, 0.15, 0.12, "cloth", "leather", shoe=(0.15, 0.3, 0.14)) for n, s in (("L", -1), ("R", 1))]
	return [body, gun] + legs


def healer():
	"""Chanter: a robed elder under a floating halo, staff in hand."""
	body = Part("Body")
	body.lathe([(0, 0.0), (0.86, 0.0), (0.9, 0.1), (0.62, 1.0), (0.42, 1.6), (0.5, 2.0), (0.4, 2.16), (0, 2.2)], "team", seg=24)
	body.lathe([(0.87, 0.0), (0.93, 0.1), (0.86, 0.34), (0.8, 0.3)], "accent_dark", seg=24)
	body.torus(0.47, 0.07, (0, 0, 1.45), "gold", ring=6)
	# A stole down the front, and a mantle over the shoulders.
	body.box((0.3, 0.1, 1.2), (0, 0.7, 0.78), "accent", bevel=0.03, rot=(17, 0, 0))
	body.box((0.2, 0.1, 0.2), (0, 0.84, 0.42), "gold", bevel=0.03, rot=(17, 0, 45))
	body.lathe([(0, 2.24), (0.3, 2.22), (0.6, 2.02), (0.68, 1.72), (0.6, 1.68), (0.5, 1.74), (0, 1.74)], "accent", seg=24)
	hc = (0, 0.02, 2.58)
	body.sphere(0.42, hc, "skin", seg=20, rings=12)
	body.sphere(0.45, (0, -0.1, 2.66), "white", seg=16, rings=10)
	body.sphere(0.2, (0, -0.42, 2.9), "white", seg=10, rings=8)
	for s in (-1, 1):
		body.box((0.14, 0.05, 0.035), (s * 0.16, 0.41, 2.58), "dark", rot=(0, s * -10, 0))
	body.sphere(1.0, (0, 0.42, 2.42), "dark", seg=8, rings=6, scale=(0.07, 0.05, 0.08))
	# Left hand cradles a songbook.
	body.tube([(-0.5, 0, 1.95), (-0.62, 0.25, 1.6), (-0.36, 0.56, 1.52)], [0.18, 0.2, 0.24], "team_light")
	body.sphere(0.13, (-0.3, 0.62, 1.54), "skin", seg=8, rings=6)
	body.box((0.4, 0.3, 0.09), (-0.2, 0.74, 1.6), "accent_dark", bevel=0.02, rot=(20, 0, 20))
	body.box((0.34, 0.26, 0.09), (-0.2, 0.745, 1.615), "white", bevel=0.01, rot=(20, 0, 20))

	halo = Part("Halo", (0, 0, 3.25))
	halo.torus(0.5, 0.065, halo.pivot, "accent_glow", seg=28)

	arm = Part("ArmR", (0.5, 0, 1.95))
	arm.tube([(0.5, 0, 1.95), (0.66, 0.2, 1.62), (0.62, 0.5, 1.5)], [0.18, 0.2, 0.25], "team_light")
	arm.sphere(0.14, (0.62, 0.58, 1.5), "skin", seg=8, rings=6)
	arm.cyl(0.05, 0.045, 2.75, (0.62, 0.6, 1.42), "wood", seg=8)
	arm.torus(0.24, 0.05, (0.62, 0.6, 3.0), "gold", seg=18, ring=6, rot=(90, 0, 0))
	arm.sphere(0.13, (0.62, 0.6, 3.0), "accent_glow", seg=10, rings=8)
	arm.cyl(0.09, 0.06, 0.12, (0.62, 0.6, 2.74), "gold", seg=8)
	return [body, halo, arm]


def skirmisher():
	"""Howler: a hunched wolf-beast, all ears, mane and claws."""
	body = Part("Body")
	body.tube([(0, -0.12, 0.95), (0, 0.0, 1.3), (0, 0.2, 1.72), (0, 0.36, 2.02)], [0.42, 0.44, 0.56, 0.3], "team", seg=16)
	body.sphere(1.0, (0, 0.5, 1.62), "team_light", scale=(0.36, 0.26, 0.42))
	body.torus(0.43, 0.07, (0, -0.06, 1.1), "leather", rot=(-18, 0, 0))
	hc = (0, 0.5, 2.2)
	body.sphere(0.38, hc, "team", seg=16, rings=10)
	body.tube([(0, 0.72, 2.16), (0, 1.14, 2.08)], [0.21, 0.13], "team_light", seg=10)
	body.sphere(0.08, (0, 1.24, 2.13), "dark", seg=8, rings=6)
	body.box((0.2, 0.3, 0.05), (0, 0.98, 1.97), "dark", bevel=0.02, rot=(-12, 0, 0))
	for s in (-1, 1):
		body.cyl(0.035, 0.0, 0.14, (s * 0.09, 1.12, 1.96), "white", seg=6, rot=(180, 0, 0))
		body.hull([(s * 0.1, 0.52, 2.5), (s * 0.36, 0.5, 2.44), (s * 0.24, 0.3, 2.46), (s * 0.34, 0.38, 2.98)], "accent")
		body.sphere(0.06, (s * 0.17, 0.82, 2.3), "eye_glow", seg=8, rings=6, scale=(1, 0.7, 0.7))
	# Mane down the spine.
	for y, z, h in ((0.28, 2.52, 0.4), (0.06, 2.28, 0.5), (-0.14, 1.95, 0.5), (-0.3, 1.6, 0.42), (-0.4, 1.28, 0.34)):
		body.cyl(0.26, 0.0, h * 1.5, (0, y - 0.12, z + 0.04), "accent_dark", seg=6, axis=(0, -0.75, 0.66), scale=(0.5, 1, 1))

	tail = Part("Tail", (0, -0.4, 1.0))
	tail.tube([(0, -0.4, 1.0), (0, -0.85, 1.05), (0, -1.2, 1.36), (0, -1.36, 1.76)], [0.14, 0.24, 0.22, 0.03], "team_dark", seg=10, ends=False)
	tail.tube([(0, -1.24, 1.44), (0, -1.36, 1.74), (0, -1.36, 2.0)], [0.225, 0.15, 0.02], "accent", seg=10, ends=False)

	parts = [body, tail]
	for n, s in (("L", -1), ("R", 1)):
		arm = Part("Arm" + n, (s * 0.58, 0.2, 1.78))
		arm.tube([(s * 0.58, 0.2, 1.78), (s * 0.82, 0.08, 1.3), (s * 0.74, 0.44, 0.98)], [0.2, 0.16, 0.18], "team", seg=10)
		arm.sphere(0.23, (s * 0.74, 0.5, 0.94), "team_dark", seg=10, rings=8)
		for k in (-1, 0, 1):
			x = s * 0.74 + k * 0.15
			arm.hull([(x - 0.045, 0.6, 1.0), (x + 0.045, 0.6, 1.0), (x, 0.62, 0.84), (x, 1.16, 0.7), (x, 0.9, 0.98)], "accent_light")
		parts.append(arm)
		lg = Part("Leg" + n, (s * 0.3, -0.06, 0.95))
		lg.tube([(s * 0.3, -0.06, 0.95), (s * 0.32, 0.24, 0.62), (s * 0.32, -0.08, 0.3), (s * 0.32, 0.1, 0.1)], [0.25, 0.19, 0.12, 0.13], "team_dark", seg=10)
		lg.sphere(1.0, (s * 0.32, 0.2, 0.11), "team_dark", seg=10, rings=6, scale=(0.17, 0.26, 0.11))
		for k in (-1, 0, 1):
			lg.cyl(0.035, 0.0, 0.14, (s * 0.32 + k * 0.09, 0.47, 0.07), "white", seg=6, axis=(0, 1, -0.2))
		parts.append(lg)
	return parts


def drummer():
	"""Drummer: a marching-band drummer, shako and all, drum slung in front."""
	body = Part("Body")
	body.lathe([(0, 0.8), (0.48, 0.85), (0.54, 1.3), (0.6, 1.85), (0.5, 2.05), (0.2, 2.15), (0, 2.15)], "team", scale=(1, 0.8, 1))
	body.torus(0.5, 0.07, (0, 0, 0.98), "white", scale=(1, 0.8, 1))
	for z in (1.5, 1.75, 2.0):
		for s in (-1, 1):
			body.sphere(0.055, (s * 0.14, 0.46 - (z - 1.5) * 0.06, z), "gold", seg=8, rings=6)
	for s in (-1, 1):
		body.sphere(1.0, (s * 0.6, 0, 2.08), "accent", scale=(0.3, 0.3, 0.1))
		body.torus(0.26, 0.05, (s * 0.62, 0, 2.02), "gold", seg=14, ring=6)
		# Sling straps from the shoulders down to the drum.
		body.tube([(s * 0.36, 0.3, 2.08), (s * 0.45, 0.5, 1.62)], 0.05, "white", seg=6, ends=False)
	hc = (0, 0.03, 2.52)
	body.sphere(0.42, hc, "skin", seg=20, rings=12)
	eyes(body, hc, 0.42, up=0.02)
	body.sphere(1.0, (0, 0.4, 2.36), "dark", seg=8, rings=6, scale=(0.1, 0.05, 0.06))
	body.torus(0.4, 0.035, (0, 0.03, 2.4), "gold", seg=18, ring=6, rot=(62, 0, 0))
	# Shako with a brim and a plume.
	body.lathe([(0.39, 2.76), (0.36, 3.22), (0.33, 3.26), (0, 3.26)], "team_dark", loc=(0, 0.02, 0))
	body.torus(0.385, 0.045, (0, 0.02, 2.8), "gold", ring=6)
	body.cyl(0.4, 0.4, 0.05, (0, 0.24, 2.76), "dark", seg=16, scale=(1, 1.0, 1))
	body.sphere(0.1, (0, 0.38, 3.02), "gold", seg=8, rings=6, scale=(1, 0.5, 1.2))
	body.tube([(0, 0.3, 3.2), (0, 0.3, 3.5), (0, 0.22, 3.7)], [0.08, 0.16, 0.03], "accent", seg=8, ends=False)

	drum = Part("Drum", (0, 0.98, 1.34))
	d = drum.pivot
	tilt = (-10, 0, 0)
	up = Euler((math.radians(-10), 0, 0)).to_matrix() @ Vector((0, 0, 1))
	drum.cyl(0.68, 0.68, 0.56, d, "accent", seg=24, rot=tilt)
	drum.cyl(0.63, 0.63, 0.04, d + up * 0.29, "white", seg=24, rot=tilt)
	for k in (-1, 1):
		drum.torus(0.69, 0.055, d + up * (k * 0.27), "gold", seg=28, ring=6, rot=tilt)
	for i in range(8):
		a = math.tau * (i + 0.5) / 8
		side = Euler((math.radians(-10), 0, 0)).to_matrix() @ Vector((math.cos(a) * 0.7, math.sin(a) * 0.7, 0))
		drum.cyl(0.03, 0.03, 0.5, d + side, "white", seg=6, rot=tilt)

	parts = [body, drum]
	for n, s in (("L", -1), ("R", 1)):
		arm = Part("Hand" + n, (s * 0.58, 0, 1.95))
		arm.tube([(s * 0.58, 0, 1.95), (s * 0.78, 0.12, 1.56), (s * 0.5, 0.56, 1.84)], [0.17, 0.15, 0.13], "team")
		arm.sphere(0.14, (s * 0.48, 0.6, 1.87), "skin", seg=8, rings=6)
		arm.tube([(s * 0.52, 0.5, 1.92), (s * 0.26, 1.08, 1.74)], [0.04, 0.035], "wood", seg=6, ends=False)
		arm.sphere(0.075, (s * 0.26, 1.08, 1.74), "accent_light", seg=8, rings=6)
		parts.append(arm)
		parts.append(leg("Leg" + n, s, 0.24, 0.9, 0.2, 0.17, "cloth", "dark"))
	return parts


def warden():
	"""Warden: a knight behind a tower shield, sceptre in the other hand."""
	body = Part("Body")
	body.lathe([(0, 0.9), (0.54, 0.95), (0.6, 1.3), (0.74, 1.95), (0.64, 2.2), (0.3, 2.3), (0, 2.3)], "team", seg=24, scale=(1, 0.78, 1))
	body.lathe([(0.56, 1.34), (0.78, 0.72), (0.7, 0.72), (0.5, 1.2)], "team_dark", seg=24, scale=(1, 0.8, 1))
	body.torus(0.6, 0.08, (0, 0, 1.32), "gold", scale=(1, 0.78, 1))
	body.plate([(-0.2, 0.2), (0.2, 0.2), (0.2, -0.05), (0, -0.26), (-0.2, -0.05)], 0.1, "gold", bevel=0.02, loc=(0, 0.52, 1.84))
	for s in (-1, 1):
		body.sphere(0.4, (s * 0.8, 0, 2.2), "accent", scale=(1, 1, 0.8))
		body.torus(0.4, 0.05, (s * 0.8, 0, 2.1), "gold", ring=6, scale=(1, 1, 0.8))
	# Great helm with a visor slit and a crest.
	hc = (0, 0.02, 2.68)
	body.sphere(0.42, hc, "metal", seg=20, rings=12, scale=(1, 1, 1.08))
	body.box((0.56, 0.12, 0.08), (0, 0.37, 2.7), "dark", bevel=0.02)
	body.box((0.07, 0.1, 0.36), (0, 0.4, 2.62), "gold", bevel=0.02)
	body.torus(0.42, 0.04, (0, 0.02, 2.5), "gold", ring=6)
	body.plate([(-0.5, 0.0), (-0.56, 0.3), (-0.2, 0.46), (0.3, 0.42), (0.5, 0.2), (0.46, 0.0)], 0.1, "accent", bevel=0.03, loc=(0, 0.0, 2.98), rot=(0, 0, 90))
	# Shield arm.
	body.tube([(-0.74, 0, 2.1), (-0.86, 0.4, 1.66), (-0.5, 0.74, 1.52)], [0.2, 0.18, 0.16], "team", seg=10)

	shield = Part("Shield", (-0.2, 0.92, 1.38))
	c = shield.pivot
	shield.plate([(-0.76, 1.0), (0.76, 1.0), (0.76, -0.3), (0, -1.02), (-0.76, -0.3)], 0.1, "metal", bevel=0.03, loc=c + Vector((0, -0.04, 0)))
	shield.plate([(-0.66, 0.9), (0.66, 0.9), (0.66, -0.26), (0, -0.88), (-0.66, -0.26)], 0.14, "accent", bevel=0.04, loc=c + Vector((0, 0.02, 0)))
	shield.box((0.14, 0.08, 1.5), c + Vector((0, 0.09, -0.02)), "accent_light", bevel=0.02)
	shield.box((1.1, 0.08, 0.14), c + Vector((0, 0.09, 0.4)), "accent_light", bevel=0.02)
	shield.sphere(0.26, c + Vector((0, 0.1, 0.4)), "gold", scale=(1, 0.5, 1))

	arm = Part("ArmR", (0.76, 0, 2.1))
	arm.tube([(0.76, 0, 2.1), (0.94, 0.04, 1.6), (0.86, 0.36, 1.3)], [0.2, 0.18, 0.16], "team", seg=10)
	arm.sphere(0.19, (0.86, 0.42, 1.28), "metal", seg=10, rings=8)
	arm.cyl(0.05, 0.05, 1.5, (0.86, 0.46, 1.6), "gold", seg=8)
	arm.sphere(0.17, (0.86, 0.46, 2.45), "accent_glow", seg=12, rings=8)
	for a in range(4):
		arm.plate([(0.0, -0.2), (0.3, 0.0), (0.0, 0.2)], 0.05, "gold", loc=(0.86, 0.46, 2.45), rot=(0, 0, a * 90 + 45))
	arm.cyl(0.08, 0.08, 0.1, (0.86, 0.46, 0.86), "gold", seg=8)

	parts = [body, shield, arm]
	for n, s in (("L", -1), ("R", 1)):
		lg = leg("Leg" + n, s, 0.3, 1.0, 0.24, 0.2, "team_dark", "metal", shoe=(0.24, 0.38, 0.18))
		lg.sphere(0.2, (s * 0.3, 0.14, 0.62), "accent", seg=10, rings=8, scale=(1, 0.7, 1.2))
		parts.append(lg)
	return parts


def wraith():
	"""Banshee: a floating spectre, hair streaming, an orb held overhead."""
	body = Part("Body")
	body.tube([(0, 0, 2.2), (0, 0, 1.9), (0, 0, 1.55), (0, -0.06, 1.1), (0, -0.2, 0.7), (0, -0.46, 0.38), (0, -0.8, 0.2)], [0.26, 0.34, 0.26, 0.42, 0.4, 0.24, 0.02], "team", seg=16, ends=False)
	body.torus(0.27, 0.05, (0, 0, 1.55), "accent_dark", ring=6)
	# Ragged hem.
	for a, l in ((30, 0.5), (90, 0.4), (150, 0.5), (215, 0.42), (325, 0.42)):
		x, y = math.cos(math.radians(a)), math.sin(math.radians(a))
		body.hull([(x * 0.38 - y * 0.14, y * 0.38 + x * 0.14 - 0.12, 0.95), (x * 0.38 + y * 0.14, y * 0.38 - x * 0.14 - 0.12, 0.95), (x * 0.2, y * 0.2 - 0.12, 1.0), (x * 0.5, y * 0.5 - 0.3, 0.95 - l)], "team_dark")
	# The collar: a wide flared cup around the neck.
	body.lathe([(0.22, 2.02), (0.7, 2.4), (0.74, 2.47), (0.67, 2.47), (0.2, 2.14)], "accent", seg=24, split=2, mat2="accent_dark", scale=(1, 0.9, 1))
	hc = (0, 0.04, 2.7)
	body.sphere(0.36, hc, "pale", seg=18, rings=12, scale=(1, 1, 1.1))
	for s in (-1, 1):
		body.sphere(0.1, (s * 0.14, 0.34, 2.72), "dark", seg=8, rings=6, scale=(1, 0.5, 1.3))
		body.sphere(0.04, (s * 0.14, 0.39, 2.72), "accent_glow", seg=6, rings=4)
	body.sphere(1.0, (0, 0.36, 2.5), "dark", seg=8, rings=6, scale=(0.09, 0.06, 0.14))
	# Hair: a cap and streaming locks.
	body.sphere(0.39, (0, -0.06, 2.78), "pale", seg=16, rings=10, scale=(1, 1, 1.05))
	for x, back, drop in ((-0.3, 0.5, 1.0), (-0.14, 0.7, 0.8), (0.02, 0.78, 0.66), (0.18, 0.66, 0.9), (0.32, 0.48, 1.05)):
		body.tube([(x, -0.22, 2.82), (x * 1.6, -0.2 - back * 0.5, 2.9 - drop * 0.25), (x * 2.0, -0.2 - back, 2.82 - drop * 0.75), (x * 2.2, -0.3 - back * 1.15, 2.8 - drop)], [0.17, 0.15, 0.1, 0.015], "pale", seg=8, ends=False)
	# Arms flung up, sleeves hanging.
	for s in (-1, 1):
		body.tube([(s * 0.28, 0, 2.1), (s * 0.66, 0.26, 1.96), (s * 0.6, 0.5, 2.5)], [0.14, 0.13, 0.2], "team_light", seg=10, ends=False)
		body.hull([(s * 0.66, 0.2, 1.9), (s * 0.6, 0.5, 2.36), (s * 0.5, 0.36, 2.2), (s * 0.78, 0.3, 1.3), (s * 0.74, 0.42, 2.1)], "team_dark")
		body.sphere(0.11, (s * 0.58, 0.54, 2.62), "pale", seg=8, rings=6, scale=(0.8, 0.8, 1.4))
		for k in (-1, 0, 1):
			body.cyl(0.03, 0.0, 0.22, (s * 0.58 + k * 0.07, 0.56, 2.84), "pale", seg=5, axis=(k * 0.25 - s * 0.3, 0.1, 1))

	orb = Part("Orb", (0, 0.3, 3.3))
	orb.sphere(0.25, orb.pivot, "accent_glow", seg=16, rings=10)
	orb.torus(0.4, 0.03, orb.pivot, "accent", seg=24, ring=6, rot=(24, 20, 0))
	orb.torus(0.34, 0.025, orb.pivot, "accent_light", seg=24, ring=6, rot=(-50, -30, 0))
	return [body, orb]


# --- Minions and towers ------------------------------------------------------------

def minion():
	"""Minion: a stubby foot soldier in a spiked helmet, sword up, shield out."""
	body = Part("Body")
	body.lathe([(0, 0.4), (0.33, 0.44), (0.4, 0.7), (0.36, 0.98), (0.2, 1.06), (0, 1.06)], "team_dark", seg=12)
	body.torus(0.38, 0.05, (0, 0, 0.6), "leather", seg=12, ring=6)
	hc = (0, 0.03, 1.2)
	body.sphere(0.26, hc, "skin", seg=12, rings=8)
	eyes(body, hc, 0.26, spread=0.1, up=-0.02, size=0.045)
	body.lathe([(0.34, 1.2), (0.3, 1.24), (0.3, 1.34), (0.22, 1.47), (0.08, 1.53), (0, 1.53)], "team_light", seg=12, loc=(0, -0.02, 0))
	body.cyl(0.09, 0.0, 0.34, (0, -0.02, 1.66), "white", seg=8)
	# Shield arm.
	body.tube([(-0.36, 0, 0.95), (-0.5, 0.14, 0.74)], [0.1, 0.09], "team_dark", seg=8)
	body.cyl(0.3, 0.3, 0.07, (-0.5, 0.3, 0.74), "team", seg=12, axis=(-0.35, 1, 0))
	body.torus(0.3, 0.035, (-0.5, 0.3, 0.74), "white", seg=12, ring=6, axis=(-0.35, 1, 0))
	body.sphere(0.09, (-0.51, 0.34, 0.74), "gold", seg=8, rings=6)

	arm = Part("ArmR", (0.36, 0, 0.95))
	arm.tube([(0.36, 0, 0.95), (0.48, 0.1, 0.78), (0.46, 0.34, 0.86)], [0.1, 0.09, 0.09], "team_dark", seg=8)
	arm.sphere(0.1, (0.46, 0.38, 0.88), "skin", seg=8, rings=6)
	arm.box((0.08, 0.035, 0.62), (0.46, 0.4, 1.28), "metal", bevel=0.012)
	arm.hull([(0.42, 0.383, 1.59), (0.5, 0.383, 1.59), (0.42, 0.417, 1.59), (0.5, 0.417, 1.59), (0.46, 0.4, 1.72)], "metal")
	arm.box((0.24, 0.07, 0.06), (0.46, 0.4, 0.98), "gold", bevel=0.015)

	legs = [leg("Leg" + n, s, 0.16, 0.46, 0.13, 0.11, "cloth", "dark", shoe=(0.13, 0.2, 0.1)) for n, s in (("L", -1), ("R", 1))]
	return [body, arm] + legs


def tower():
	"""Turret: a stone tower crowned by the crystal that fires the beam."""
	body = Part("Body")
	body.lathe([(0, 0), (1.7, 0), (1.7, 0.3), (1.5, 0.45), (1.5, 0.85), (1.25, 1.0), (0, 1.0)], "stone_dark", seg=8, rot=(0, 0, 22.5))
	body.lathe([(0, 0.95), (1.12, 1.0), (0.82, 4.4), (0, 4.4)], "stone", seg=12)
	for z, r in ((1.75, 1.07), (3.0, 0.96)):
		body.torus(r, 0.08, (0, 0, z), "stone_dark", seg=12, ring=6)
	body.torus(1.02, 0.13, (0, 0, 2.3), "team", seg=12, ring=6)
	for a in (0, 90, 180, 270):
		ca, sa = math.cos(math.radians(a)), math.sin(math.radians(a))
		# A banner on each face, and an arrow slit between them.
		body.plate([(-0.3, 0.0), (0.3, 0.0), (0.3, -0.95), (0.0, -1.25), (-0.3, -0.95)], 0.06, "team", loc=(-sa * 0.99, ca * 0.99, 4.25), rot=(0, 0, a))
		body.box((0.76, 0.1, 0.1), (-sa * 1.0, ca * 1.0, 4.25), "gold", bevel=0.02, rot=(0, 0, a))
		body.sphere(0.1, (-sa * 1.03, ca * 1.03, 3.75), "gold", seg=8, rings=6, scale=(1, 1, 1))
		cb, sb = math.cos(math.radians(a + 45)), math.sin(math.radians(a + 45))
		body.box((0.16, 0.16, 0.55), (-sb * 0.88, cb * 0.88, 3.6), "dark", rot=(0, 0, a + 45))
	body.box((0.56, 0.2, 0.8), (0, 1.02, 1.4), "wood", bevel=0.05)
	body.box((0.68, 0.16, 0.92), (0, 0.98, 1.42), "stone_dark", bevel=0.05)
	# Crown: a flared platform with merlons, and a cradle for the crystal.
	body.lathe([(0.8, 4.3), (1.32, 4.78), (1.32, 5.08), (1.02, 5.08), (1.02, 4.92), (0, 4.92)], "stone_dark", seg=12)
	for i in range(6):
		a = math.tau * i / 6
		body.box((0.4, 0.3, 0.42), (math.cos(a) * 1.17, math.sin(a) * 1.17, 5.25), "stone", bevel=0.04, rot=(0, 0, math.degrees(a) + 90))
	body.lathe([(0.55, 4.9), (0.4, 5.1), (0.14, 5.24), (0, 5.24)], "gold", seg=12)
	body.torus(0.5, 0.06, (0, 0, 4.98), "team", seg=12, ring=6)

	crystal = Part("Crystal", (0, 0, 6.2))
	crystal.lathe([(0, -0.85), (0.6, 0.0), (0, 0.85)], "team_light_glow", seg=6, loc=crystal.pivot)
	ring_a = Part("RingA", (0, 0, 6.2))
	ring_a.torus(1.0, 0.05, ring_a.pivot, "gold", seg=28, ring=6, rot=(24, 0, 0))
	ring_b = Part("RingB", (0, 0, 6.2))
	ring_b.torus(0.82, 0.04, ring_b.pivot, "gold", seg=28, ring=6, rot=(0, -30, 0))
	for a in (0, 120, 240):
		ring_b.sphere(0.09, ring_b.pivot + Euler((0, math.radians(-30), 0)).to_matrix() @ Vector((0.82 * math.cos(math.radians(a)), 0.82 * math.sin(math.radians(a)), 0)), "team_light_glow", seg=8, rings=6)

	return [body, crystal, ring_a, ring_b]


def rubble():
	"""What a fallen tower leaves behind (placed by Match._leave_rubble)."""
	rubble = Part("Rubble")
	rubble.lathe([(0, 0), (1.7, 0), (1.7, 0.3), (1.5, 0.45), (1.4, 0.75), (1.0, 0.55), (0, 0.65)], "stone_dark", seg=8, rot=(0, 0, 22.5))
	for size, loc, rot in (
		((0.9, 0.7, 0.6), (0.5, 0.3, 0.85), (12, 20, 30)),
		((0.7, 0.6, 0.5), (-0.6, 0.5, 0.8), (-15, 8, 70)),
		((0.8, 0.5, 0.5), (-0.2, -0.7, 0.8), (20, -14, 10)),
		((0.5, 0.5, 0.4), (0.1, 0.1, 1.2), (30, 25, 45)),
		((0.6, 0.45, 0.4), (1.9, 0.7, 0.2), (10, 5, 40)),
		((0.5, 0.4, 0.35), (-1.7, -1.2, 0.17), (4, 12, 15)),
		((0.45, 0.4, 0.3), (0.9, -1.9, 0.15), (8, -6, 60)),
		((0.4, 0.3, 0.3), (-2.0, 0.9, 0.15), (-8, 10, 25)),
	):
		rubble.box(size, loc, "stone", bevel=0.06, rot=rot)
	rubble.lathe([(0, -0.5), (0.34, 0.0), (0, 0.5)], "cloth", seg=6, loc=(1.2, -0.9, 0.3), rot=(70, 20, 0))
	rubble.plate([(-0.3, 0.0), (0.3, 0.0), (0.3, -0.7), (0.0, -0.95), (-0.3, -0.7)], 0.05, "team_dark", loc=(-0.9, 1.5, 0.06), rot=(84, 0, 200))
	return [rubble]


def monster_small():
	"""Grumbler: a squat, wide-mouthed jungle critter. Its hide is the accent."""
	body = Part("Body")
	body.sphere(1.0, (0, 0, 0.88), "accent", seg=18, rings=12, scale=(0.76, 0.72, 0.68))
	body.sphere(1.0, (0, 0.26, 0.7), "accent_light", seg=14, rings=10, scale=(0.56, 0.5, 0.46))
	body.sphere(1.0, (0, 0.6, 0.8), "dark", seg=12, rings=8, scale=(0.44, 0.16, 0.11))
	for s in (-1, 1):
		body.cyl(0.07, 0.0, 0.3, (s * 0.3, 0.7, 0.93), "white", seg=6, axis=(s * 0.15, 0.1, 1))
		body.sphere(0.11, (s * 0.24, 0.58, 1.16), "eye_glow", seg=8, rings=6)
		body.box((0.3, 0.1, 0.08), (s * 0.24, 0.6, 1.3), "accent_dark", bevel=0.02, rot=(-20, -s * 22, 0))
		body.tube([(s * 0.36, 0.05, 1.38), (s * 0.56, 0.05, 1.62), (s * 0.6, 0.12, 1.9)], [0.13, 0.1, 0.015], "white", seg=8, ends=False)
	for y, z, h in ((-0.2, 1.5, 0.34), (-0.48, 1.25, 0.4), (-0.66, 0.9, 0.34)):
		body.cyl(0.16, 0.0, h, (0, y, z), "accent_dark", seg=6, axis=(0, -0.7, 0.7), scale=(0.6, 1, 1))
	parts = [body]
	for n, s in (("L", -1), ("R", 1)):
		arm = Part("Arm" + n, (s * 0.68, 0.1, 0.98))
		arm.tube([(s * 0.68, 0.1, 0.98), (s * 0.92, 0.2, 0.7), (s * 0.88, 0.4, 0.46)], [0.17, 0.15, 0.17], "accent", seg=8)
		for k in (-1, 0, 1):
			arm.cyl(0.045, 0.0, 0.22, (s * 0.88 + k * 0.1, 0.56, 0.4), "white", seg=6, axis=(0, 1, -0.4))
		parts.append(arm)
		lg = leg("Leg" + n, s, 0.34, 0.42, 0.2, 0.18, "accent_dark", "accent_dark", shoe=(0.2, 0.3, 0.13))
		parts.append(lg)
	return parts


def monster_big():
	"""The big camp's brute: horned, hunched, knuckles on the ground."""
	body = Part("Body")
	body.tube([(0, -0.25, 1.1), (0, -0.05, 1.5), (0, 0.25, 2.0), (0, 0.5, 2.4)], [0.72, 0.85, 1.0, 0.5], "accent", seg=18)
	body.sphere(1.0, (0, 0.6, 1.6), "accent_light", seg=14, rings=10, scale=(0.7, 0.5, 0.7))
	hc = (0, 0.8, 2.5)
	body.sphere(0.5, hc, "accent", seg=16, rings=10)
	body.box((0.66, 0.46, 0.3), (0, 1.0, 2.2), "accent_light", bevel=0.09)
	body.box((0.5, 0.1, 0.07), (0, 1.22, 2.33), "dark")
	for s in (-1, 1):
		body.cyl(0.08, 0.0, 0.36, (s * 0.24, 1.18, 2.5), "white", seg=6, axis=(s * 0.1, 0.1, 1))
		body.sphere(0.1, (s * 0.2, 1.24, 2.62), "eye_glow", seg=8, rings=6, scale=(1, 0.7, 0.8))
		body.box((0.3, 0.14, 0.1), (s * 0.2, 1.2, 2.76), "accent_dark", bevel=0.03, rot=(-15, -s * 24, 0))
		body.tube([(s * 0.36, 0.7, 2.82), (s * 0.82, 0.62, 3.0), (s * 1.0, 0.82, 3.42)], [0.2, 0.17, 0.02], "white", seg=8, ends=False)
		body.sphere(0.44, (s * 0.98, 0.2, 2.2), "accent_dark", seg=12, rings=8, scale=(1, 1, 0.8))
	for y, z, h in ((0.3, 2.92, 0.6), (-0.05, 2.74, 0.8), (-0.45, 2.3, 0.8), (-0.72, 1.8, 0.66), (-0.82, 1.3, 0.5)):
		body.cyl(0.3, 0.0, h, (0, y, z), "accent_dark", seg=6, axis=(0, -0.7, 0.72), scale=(0.55, 1, 1))
	parts = [body]
	for n, s in (("L", -1), ("R", 1)):
		arm = Part("Arm" + n, (s * 1.0, 0.2, 2.15))
		arm.tube([(s * 1.0, 0.2, 2.15), (s * 1.32, 0.2, 1.4), (s * 1.22, 0.6, 0.7)], [0.34, 0.29, 0.34], "accent", seg=12)
		arm.sphere(0.44, (s * 1.22, 0.68, 0.5), "accent_dark", seg=12, rings=8)
		for k in (-1, 0, 1):
			arm.sphere(0.11, (s * 1.22 + k * 0.22, 1.04, 0.5), "white", seg=8, rings=6)
		parts.append(arm)
		parts.append(leg("Leg" + n, s, 0.5, 1.0, 0.38, 0.3, "accent_dark", "accent_dark", shoe=(0.36, 0.5, 0.22), y=-0.15))
	return parts


def core():
	"""The core: a faceted heart of team-coloured light over a stone dais."""
	body = Part("Body")
	body.lathe([(0, 0), (2.3, 0), (2.3, 0.35), (2.0, 0.5), (2.0, 0.9), (1.6, 1.1), (1.6, 1.4), (0, 1.4)], "stone_dark", seg=8, rot=(0, 0, 22.5))
	body.lathe([(2.02, 0.56), (2.08, 0.62), (2.08, 0.8), (2.02, 0.86)], "team", seg=8, rot=(0, 0, 22.5))
	body.lathe([(1.25, 1.38), (1.0, 1.6), (0.4, 1.72), (0, 1.72)], "gold", seg=16)
	body.torus(1.3, 0.09, (0, 0, 1.42), "team", seg=16, ring=6)
	for i in range(4):
		a = math.radians(45 + i * 90)
		x, y = math.cos(a) * 1.92, math.sin(a) * 1.92
		# An obelisk on each corner, tipped with a light.
		body.lathe([(0, 0.3), (0.34, 0.3), (0.24, 1.9), (0.3, 1.96), (0.3, 2.06), (0, 2.06)], "stone", seg=4, loc=(x, y, 0), rot=(0, 0, math.degrees(a) + 45))
		body.lathe([(0, -0.26), (0.2, 0.0), (0, 0.26)], "team_light_glow", seg=4, loc=(x, y, 2.36), rot=(0, 0, math.degrees(a) + 45))
		body.box((0.5, 0.5, 0.16), (x, y, 0.5), "stone", bevel=0.04, rot=(0, 0, math.degrees(a)))
	for i in range(4):
		a = math.radians(i * 90)
		body.plate([(-0.34, 0.0), (0.34, 0.0), (0.34, -0.5), (0.0, -0.72), (-0.34, -0.5)], 0.07, "team", loc=(-math.sin(a) * 1.63, math.cos(a) * 1.63, 1.34), rot=(0, 0, math.degrees(a)))
		body.sphere(0.1, (-math.sin(a) * 1.68, math.cos(a) * 1.68, 1.02), "gold", seg=8, rings=6)

	heart = Part("Heart", (0, 0, 3.2))
	heart.ico(1.4, heart.pivot, "team_light_glow")
	ring_a = Part("RingA", (0, 0, 3.2))
	ring_a.torus(2.0, 0.09, ring_a.pivot, "gold", seg=36, ring=6, rot=(25, 0, 0))
	tilt = Euler((math.radians(25), 0, 0)).to_matrix()
	for i in range(4):
		a = math.radians(i * 90)
		ring_a.box((0.3, 0.3, 0.3), ring_a.pivot + tilt @ Vector((math.cos(a) * 2.0, math.sin(a) * 2.0, 0)), "team_light_glow", bevel=0.05, rot=(25, 0, 45))
	ring_b = Part("RingB", (0, 0, 3.2))
	ring_b.torus(1.72, 0.06, ring_b.pivot, "gold", seg=36, ring=6, rot=(0, -38, 0))
	return [body, heart, ring_a, ring_b]


# name: (folder under models/, builder)
MODELS = {
	"caster": ("heroes", caster), "tank": ("heroes", tank), "sniper": ("heroes", sniper), "healer": ("heroes", healer),
	"skirmisher": ("heroes", skirmisher), "drummer": ("heroes", drummer), "warden": ("heroes", warden), "wraith": ("heroes", wraith),
	"minion": ("units", minion), "tower": ("units", tower), "rubble": ("units", rubble),
	"monster_small": ("units", monster_small), "monster_big": ("units", monster_big), "core": ("units", core),
}


# --- Build / export / preview ------------------------------------------------------

def clear() -> None:
	for ob in list(bpy.data.objects):
		bpy.data.objects.remove(ob, do_unlink=True)
	for block in (bpy.data.meshes, bpy.data.materials, bpy.data.lights, bpy.data.cameras):
		for item in list(block):
			block.remove(item)


def build(shape: str, offset=Vector((0, 0, 0)), team=0, suffix="") -> list:
	global variant, team_rgb, accent_rgb
	variant = suffix
	team_rgb = TEAMS[team]
	accent_rgb = ACCENTS.get(shape, (1.0, 1.0, 1.0))
	return [p.finish(offset, suffix) for p in MODELS[shape][1]()]


def export(root: str, shapes: list) -> None:
	for shape in shapes:
		folder = os.path.join(root, MODELS[shape][0])
		os.makedirs(folder, exist_ok=True)
		clear()
		obs = build(shape)
		tris = sum(len(p.vertices) - 2 for ob in obs for p in ob.data.polygons)
		path = os.path.join(folder, shape + ".glb")
		bpy.ops.export_scene.gltf(filepath=path, export_format="GLB", export_yup=True, export_apply=True, export_animations=False, export_cameras=False, export_lights=False)
		print("EXPORTED %s: %d objects, %d triangles" % (path, len(obs), tris))


def _camera(name: str, target: Vector, direction: Vector, scale: float):
	cam = bpy.data.cameras.new(name)
	cam.type = "ORTHO"
	cam.ortho_scale = scale
	ob = bpy.data.objects.new(name, cam)
	d = Vector(direction).normalized()
	ob.location = target - d * 40.0
	ob.rotation_euler = d.to_track_quat("-Z", "Y").to_euler()
	bpy.context.scene.collection.objects.link(ob)
	return ob


def sheet(folder: str, shapes: list) -> None:
	"""Renders the models side by side: front, back and from the game camera."""
	os.makedirs(folder, exist_ok=True)
	clear()
	gap = 3.4
	for i, shape in enumerate(shapes):
		build(shape, Vector((i * gap, 0, 0)), team=i % 2, suffix="." + shape)
	scene = bpy.context.scene
	for engine in ("BLENDER_EEVEE", "BLENDER_EEVEE_NEXT", "BLENDER_WORKBENCH"):
		try:
			scene.render.engine = engine
			break
		except Exception:
			continue
	world = bpy.data.worlds.new("w") if scene.world is None else scene.world
	scene.world = world
	try:
		world.use_nodes = True
	except Exception:
		pass
	bg = next(n for n in world.node_tree.nodes if n.type == "BACKGROUND")
	bg.inputs[0].default_value = (0.2, 0.24, 0.22, 1.0)
	bg.inputs[1].default_value = 1.0
	sun = bpy.data.lights.new("sun", "SUN")
	sun.energy = 3.5
	so = bpy.data.objects.new("sun", sun)
	so.rotation_euler = Vector((0.5, 0.8, -1.0)).normalized().to_track_quat("-Z", "Y").to_euler()
	scene.collection.objects.link(so)
	ground = bpy.data.meshes.new("ground")
	gb = bmesh.new()
	bmesh.ops.create_grid(gb, x_segments=1, y_segments=1, size=60.0)
	gb.to_mesh(ground)
	gb.free()
	gm = bpy.data.materials.new("ground")
	gm.diffuse_color = (0.12, 0.2, 0.12, 1.0)
	try:
		gm.use_nodes = True
		next(n for n in gm.node_tree.nodes if n.type == "BSDF_PRINCIPLED").inputs["Base Color"].default_value = (0.12, 0.2, 0.12, 1.0)
	except Exception:
		pass
	ground.materials.append(gm)
	scene.collection.objects.link(bpy.data.objects.new("ground", ground))
	scene.view_settings.view_transform = "Standard"
	n = len(shapes)
	per_row = 4
	views = {"front": Vector((-0.45, -1.0, -0.4)), "back": Vector((0.45, 1.0, -0.4)), "game": Vector((0.0, 1.0, -1.59)), "side": Vector((-1.0, -0.12, -0.15))}
	for row in range((n + per_row - 1) // per_row):
		count = min(per_row, n - row * per_row)
		tall = bool({"tower", "core"} & set(shapes[row * per_row:row * per_row + count]))
		mid = Vector(((row * per_row + (count - 1) * 0.5) * gap, 0, 3.5 if tall else 1.6))
		for view, d in views.items():
			if view == "side" and count > 1:
				continue
			scene.camera = _camera("cam", mid, d, 11.0 if tall else (gap * count + 2.4 if count > 1 else 5.2))
			scene.render.resolution_x = 1000 if tall else (400 * count if count > 1 else 900)
			scene.render.resolution_y = 1000 if tall else (520 if count > 1 else 900)
			scene.render.filepath = os.path.join(folder, "%s_%d.png" % (view, row))
			bpy.ops.render.render(write_still=True)
			print("RENDERED", scene.render.filepath)


if __name__ == "__main__":
	args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
	mode = args[0] if args else "export"
	out = args[1] if len(args) > 1 else "models"
	names = args[2:] or list(MODELS)
	if mode == "sheet":
		sheet(out, names)
	else:
		export(out, names)
