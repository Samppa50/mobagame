## Minion, Monster, Tower and Core live in one file as inner classes of this script.
## (Kept together because each is only a few lines of host AI.)
class_name Structures
extends RefCounted


class Minion extends Unit:
	var _route := []           # lane waypoints still ahead; the last is the enemy core
	var _offset := Vector3.ZERO  # sideways place in the wave's formation
	var _path := []
	var _repath := 0.0

	func _configure() -> void:
		max_hp = Tune.MINION_HP
		radius = 0.45
		mobile = true
		hop = 0.14
		_plan_route()
		bar_height = 2.0
		bar_size = Vector2(1.3, 0.14)
		add_model("res://models/units/minion.glb")

	## A chop of the sword: the arm is held forward, so turning it down
	## brings the blade over.
	func _anim(anim: String) -> void:
		if anim == "attack":
			pulse(self, "_lunge", 0.35, 0.07, 0.16)
			_move("ArmR", "rotation:x", -1.3, 0.07, 0.18)
		else:
			super(anim)

	## The rest of this minion's lane from where it stands, then the enemy core.
	func _plan_route() -> void:
		var m := Tune.map()
		if lane < 0:
			lane = Tune.nearest_lane(position)
		var pts: Array = m["lanes"][lane].duplicate()
		if team == 1:
			pts.reverse()
		var first := 1
		for i in range(1, pts.size()):
			if Tune.path_dist(position, [pts[i - 1], pts[i]]) < Tune.path_dist(position, [pts[first - 1], pts[first]]):
				first = i
		_route = pts.slice(first)
		_route.append(m["cores"][1 - team])
		_offset = spawn_data.get("off", Vector3.ZERO)

	func host_tick(delta: float) -> void:
		_atk_cd = maxf(0.0, _atk_cd - delta)
		var foe := nearest_enemy(Tune.MINION_AGGRO)
		if foe != null:
			_repath = 0.0
			if flat_dist(foe) <= Tune.MINION_RANGE + foe.radius:
				if _atk_cd <= 0.0:
					_atk_cd = Tune.MINION_CD
					play_anim.rpc("attack", foe.position)
					match_node().deal_damage(self, foe, Tune.MINION_DMG)
			else:
				step_toward(foe.position, Tune.MINION_SPEED, delta)
		else:
			_march(delta)
		net_pos = position

	## March down the lane, waypoint by waypoint, then close in on the core.
	func _march(delta: float) -> void:
		var last := _route.size() == 1
		var goal: Vector3 = _route[0] if last else Tune.clamp_to_map(_route[0] + _offset)
		var left := Vector2(goal.x - position.x, goal.z - position.z).length()
		if last:
			if left <= 3.4:
				return
		elif left <= 1.5:
			_route.pop_front()
			_repath = 0.0
			return
		# Usually a straight walk; after chasing someone off the lane this
		# finds the way back around the trees.
		_repath -= delta
		if _repath <= 0.0 or _path.is_empty():
			_repath = 0.5
			_path = Tune.route(position, goal)
		if step_toward(_path[0], Tune.MINION_SPEED, delta) and _path.size() > 1:
			_path.pop_front()


## Neutral jungle monster: idle at its camp until a hero provokes it.
class Monster extends Unit:
	var spec := {}
	var _home := Vector3.ZERO
	var _foe: Unit = null
	var _swipe := 0            # attacks so far, to alternate claws

	func _configure() -> void:
		spec = Tune.MONSTERS[spawn_data.get("size", "small")]
		var s: float = spec["scale"]
		max_hp = spec["hp"]
		radius = 0.75 * s
		mobile = true
		hop = 0.25
		bar_height = 2.3 * s
		bar_size = Vector2(1.8 * s, 0.2 + 0.06 * (s - 1.0))
		_home = position
		# One model per camp size, built at its real size; the hide is the model's accent.
		var hide := Color(0.5, 0.36, 0.62) if s > 1.2 else Color(0.42, 0.5, 0.3)
		add_model("res://models/units/monster_%s.glb" % ("big" if s > 1.2 else "small"), hide)

	## The small one swipes with one claw at a time; the big one brings both
	## fists down.
	func _anim(anim: String) -> void:
		if anim != "attack":
			super(anim)
			return
		pulse(self, "_lunge", 0.5, 0.07, 0.16)
		_swipe += 1
		if spec["scale"] > 1.2:
			_move("ArmL", "rotation:x", 1.9, 0.12, 0.14)
			_move("ArmR", "rotation:x", 1.9, 0.12, 0.14)
		else:
			_move("ArmL" if _swipe % 2 == 0 else "ArmR", "rotation:x", 1.6, 0.06, 0.16)

	## Called by the match when a hero damages this monster.
	func provoke(by: Unit) -> void:
		if _foe == null or not is_instance_valid(_foe):
			_foe = by

	func host_tick(delta: float) -> void:
		_atk_cd = maxf(0.0, _atk_cd - delta)
		if _foe != null and (not is_instance_valid(_foe) or not _foe.targetable() \
				or Vector2(_foe.position.x - _home.x, _foe.position.z - _home.z).length() > Tune.MONSTER_LEASH):
			_foe = null
		if _foe == null:
			# Given up (or never bothered): walk home and recover.
			hp = minf(max_hp, hp + max_hp * Tune.MONSTER_REGEN * delta)
			if position.distance_to(_home) > 0.05:
				step_toward(Tune.route(position, _home)[0], Tune.MONSTER_SPEED, delta)
		elif flat_dist(_foe) <= Tune.MONSTER_RANGE + radius + _foe.radius:
			if _atk_cd <= 0.0:
				_atk_cd = spec["cd"]
				play_anim.rpc("attack", _foe.position)
				match_node().deal_damage(self, _foe, spec["dmg"])
		else:
			step_toward(Tune.route(position, _foe.position)[0], Tune.MONSTER_SPEED, delta)
		net_pos = position


class Tower extends Unit:
	var aim := ""              # replicated: name of the unit the beam is on ("" = idle)
	var heat := 0.0            # replicated: 0..1, how far the beam has ramped up
	var _crystal: MeshInstance3D
	var _glow: StandardMaterial3D  # the crystal's material: brighter as the beam heats up
	var _lamp: OmniLight3D
	var _beam: MeshInstance3D
	var _beam_mat: StandardMaterial3D
	var _reach: MeshInstance3D # ground ring at TOWER_RANGE, shown to a nearby enemy hero
	var _reach_mat: StandardMaterial3D
	var _foe: Unit = null      # host: current beam target
	var _held := 0.0           # host: seconds the beam has been on it
	var _tick := 0.0

	func _process(delta: float) -> void:
		super(delta)
		# The crystal turns and bobs inside its two rings; firing spins it up,
		# swells it and makes it burn brighter, all from the replicated heat.
		var t := Time.get_ticks_msec() / 1000.0 + get_instance_id() % 7
		var firing := aim != "" and not dead
		_crystal.rotation.y += delta * (0.9 + heat * 6.0)
		_crystal.position.y = 6.2 + sin(t * 1.6) * 0.12
		_crystal.scale = Vector3.ONE * (1.0 + heat * 0.3 + (0.05 * sin(t * 22.0) if firing else 0.0))
		_parts["RingA"].rotation.y -= delta * (0.7 + heat * 5.0)
		_parts["RingB"].rotation.y += delta * (1.1 + heat * 7.0)
		_glow.emission_energy_multiplier = 2.5 + heat * 4.0
		_lamp.light_energy = 2.5 + heat * 3.0
		_draw_beam()
		_draw_reach()

	## A ring on the ground shows an enemy tower's reach as our hero comes
	## near: pale as a warning, red once the beam is on us.
	func _draw_reach() -> void:
		var me: Unit = match_node().my_hero()
		var near := me != null and not me.dead and not dead and me.team != team \
			and flat_dist(me) <= Tune.TOWER_RANGE + me.radius + 6.0
		if not near:
			if _reach != null:
				_reach.visible = false
			return
		if _reach == null:
			var ring := TorusMesh.new()
			ring.outer_radius = Tune.TOWER_RANGE
			ring.inner_radius = Tune.TOWER_RANGE - 0.14
			ring.rings = 96
			_reach_mat = StandardMaterial3D.new()
			_reach_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			_reach_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			_reach = MeshInstance3D.new()
			_reach.mesh = ring
			_reach.material_override = _reach_mat
			_reach.position.y = 0.1
			_reach.scale.y = 0.2
			_reach.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(_reach)
		var on_me := aim == String(me.name)
		var inside := flat_dist(me) <= Tune.TOWER_RANGE + me.radius
		var color := Color(1.0, 0.25, 0.2) if on_me else (Color(1.0, 0.7, 0.4) if inside else Color(1.0, 1.0, 1.0))
		var throb := 0.75 + 0.25 * sin(Time.get_ticks_msec() / 90.0) if on_me else 1.0
		_reach_mat.albedo_color = Color(color.r, color.g, color.b, (0.9 if on_me else 0.45) * throb)
		_reach.visible = true

	## The beam is drawn on every peer from the replicated aim and heat: it
	## thickens and turns from the team colour to white-hot as it ramps up.
	func _draw_beam() -> void:
		var target: Unit = (get_parent().get_node_or_null(aim) as Unit) if aim != "" else null
		if target == null or dead or target.dead or target.fogged:
			if _beam != null:
				_beam.visible = false
			return
		if _beam == null:
			_beam_mat = StandardMaterial3D.new()
			_beam_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			_beam_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			_beam = MeshInstance3D.new()
			_beam.mesh = BoxMesh.new()
			_beam.material_override = _beam_mat
			_beam.top_level = true
			_beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(_beam)
		var from := position + Vector3(0, 6.2, 0)
		var to := target.position + Vector3(0, 1.0, 0)
		var width := lerpf(0.1, 0.45, heat) * (1.0 + 0.15 * sin(Time.get_ticks_msec() / 40.0))
		var color := Tune.team_color(team).lightened(0.3).lerp(Color(1.0, 0.95, 0.8), heat)
		_beam_mat.albedo_color = Color(color.r, color.g, color.b, 0.9)
		_beam.visible = true
		_beam.look_at_from_position((from + to) * 0.5, to)
		_beam.scale = Vector3(width, width, from.distance_to(to))

	## An inner tower cannot be hit while a tower further out in its lane stands.
	func targetable() -> bool:
		if dead:
			return false
		for u in get_parent().get_children():
			if u.kind == "tower" and u.team == team and u.lane == lane and u.tier < tier and not u.dead:
				return false
		return true

	func _configure() -> void:
		max_hp = Tune.TOWER_HP
		radius = 1.3
		solid = true
		bar_height = 7.6
		bar_size = Vector2(3.2, 0.3)
		var color := Tune.team_color(team)
		add_model("res://models/units/tower.glb")
		_crystal = _parts["Crystal"]
		_glow = _crystal.get_surface_override_material(0)
		_lamp = OmniLight3D.new()
		_lamp.light_color = color
		_lamp.light_energy = 2.5
		_lamp.omni_range = 10.0
		_lamp.position.y = 6.2
		add_child(_lamp)

	## Keeps the beam on its target for as long as that target stays in range,
	## hitting harder the longer it has been held. A new target (minions before
	## heroes) is only picked once the old one is gone, and starts cold.
	func host_tick(delta: float) -> void:
		if _foe != null and (not is_instance_valid(_foe) or not _foe.targetable() \
				or flat_dist(_foe) - _foe.radius > Tune.TOWER_RANGE):
			_foe = null
		if _foe == null:
			_foe = nearest_enemy(Tune.TOWER_RANGE, "minion")
			if _foe == null:
				_foe = nearest_enemy(Tune.TOWER_RANGE, "hero")
			_held = 0.0
			_tick = 0.0
		if _foe == null:
			aim = ""
			heat = 0.0
			return
		aim = String(_foe.name)
		_held += delta
		heat = clampf(_held / Tune.TOWER_RAMP, 0.0, 1.0)
		_tick += delta
		if _tick >= Tune.TOWER_TICK:
			_tick -= Tune.TOWER_TICK
			match_node().deal_damage(self, _foe, lerpf(Tune.TOWER_DPS, Tune.TOWER_DPS_MAX, heat) * Tune.TOWER_TICK)

	func _sync_props() -> Array:
		return ["net_pos", "hp", "dead", "aim", "heat"]


class Core extends Unit:
	var _orb: MeshInstance3D
	var _glow: StandardMaterial3D
	var _beat := 0.0           # phase of the heartbeat

	func _configure() -> void:
		max_hp = Tune.CORE_HP
		radius = 2.0
		solid = true
		bar_height = 6.2
		bar_size = Vector2(4.4, 0.36)
		add_model("res://models/units/core.glb")
		_orb = _parts["Heart"]
		_glow = _orb.get_surface_override_material(0)
		_glow.emission_energy_multiplier = 1.8

	## The heart bobs and turns inside its two rings. As the core is worn
	## down it beats faster and harder (from the replicated hp, so on every peer).
	func _process(delta: float) -> void:
		super(delta)
		var hurt := 1.0 - clampf(hp / max_hp, 0.0, 1.0)
		_beat += delta * (1.6 + hurt * 9.0)
		_orb.position.y = 3.2 + sin(Time.get_ticks_msec() / 600.0) * 0.2
		_orb.rotation.y += delta * 0.35
		_orb.scale = Vector3.ONE * (1.0 + sin(_beat) * (0.02 + hurt * 0.07))
		_glow.emission_energy_multiplier = 1.8 + maxf(0.0, sin(_beat)) * hurt * 2.5
		_parts["RingA"].rotation.y += delta * (0.7 + hurt * 1.5)
		_parts["RingB"].rotation.y -= delta * (1.0 + hurt * 2.0)

	## The core can only be hit once every tower in one of its lanes is down.
	func targetable() -> bool:
		if dead:
			return false
		var standing := {}
		for u in get_parent().get_children():
			if u.kind == "tower" and u.team == team and not u.dead:
				standing[u.lane] = true
		return standing.size() < Tune.map()["lanes"].size()
