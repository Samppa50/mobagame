extends RefCounted
## Stages a moment of a match so that the UI can be looked at in rendered
## frames (see "Testing" in CLAUDE.md). Host only:
##   godot --path . --write-movie <dir>/f.png --fixed-fps 20 --quit-after 100 -- --dev-host --autostart=1 --bots=9 --demo=NAME
## NAME is one of:
##   aim0 .. aim3   the aim preview of Q, W, E or R
##   menu           the Esc menu
##   hurt           low health
##   dead           waiting to respawn, shop open
##   kill           our hero has just killed an enemy hero
##   tower          an enemy tower has just fallen
##   board          the scoreboard
##   end            the match has just been won
##   camp           our hero beside a big jungle camp, zoomed in (use --map=1)
##   heroes         every hero in the match lined up, zoomed in (to look at the models)


func run(m: Node, what: String) -> void:
	await m.get_tree().create_timer(2.5).timeout
	var hero: Hero = m.my_hero()
	if hero == null:
		return
	var foe_hero: Unit = null
	var foe_tower: Unit = null
	var foe_core: Unit = null
	for u: Unit in m.units.get_children():
		if u.team == hero.team or u.team == Tune.NEUTRAL:
			continue
		if u.kind == "hero" and foe_hero == null:
			foe_hero = u
		elif u.kind == "tower" and u.targetable() and foe_tower == null:
			foe_tower = u
		elif u.kind == "core":
			foe_core = u
	hero.level = 3
	match what:
		"aim0", "aim1", "aim2", "aim3":
			# Out of the base, so that the preview lies on open ground.
			hero.position = Tune.clamp_to_map(Tune.map()["lanes"][0][0] + Tune.forward(hero.team) * 10.0)
			var slot := int(what.right(1))
			m.aim_slot = slot
			# No key is really held, so keep the preview up by hand.
			while is_instance_valid(m) and m.is_inside_tree():
				m.aim_slot = slot
				await m.get_tree().process_frame
		"menu":
			m.hud._set_menu(true)
		"hurt":
			hero.position = Tune.clamp_to_map(Tune.map()["lanes"][0][0] + Tune.forward(hero.team) * 10.0)
			while is_instance_valid(m) and m.is_inside_tree():
				hero.hp = hero.max_hp * 0.15
				await m.get_tree().process_frame
		"dead":
			m.deal_damage(foe_core, hero, 99999.0)
			m.hud._toggle_shop()
		"kill":
			foe_hero.position = hero.position + Vector3(3, 0, 0)
			await m.get_tree().create_timer(0.3).timeout
			m.deal_damage(hero, foe_hero, 99999.0)
		"tower":
			hero.position = Tune.clamp_to_map(foe_tower.position + Tune.forward(foe_tower.team) * (Tune.TOWER_RANGE - 1.0))
			await m.get_tree().create_timer(1.0).timeout
			m.deal_damage(hero, foe_tower, 99999.0)
		"board":
			m.hud._board_forced = true
		"end":
			m._host_kill(foe_core, hero)
		"camp":
			# Beside a big jungle camp (maps with camps only), zoomed in.
			m.zoom = m.ZOOM_MIN
			for camp: Dictionary in Tune.map()["camps"]:
				if camp["size"] == "big":
					hero.position = camp["pos"] + Vector3(0, 0, 4.0)
					break
		"heroes":
			# Every hero in the match, one row per team, facing each other up close.
			var spot: Vector3 = Tune.clamp_to_map(Tune.map()["lanes"][0][0] + Tune.forward(hero.team) * 20.0)
			m.zoom = m.ZOOM_MIN
			while is_instance_valid(m) and m.is_inside_tree():
				var seat := [0, 0]
				for u: Unit in m.units.get_children():
					if u.kind != "hero":
						continue
					u.position = spot + Vector3((seat[u.team] - 2) * 3.6, 0.0, 3.0 if u.team == hero.team else -3.0)
					u.hp = u.max_hp
					seat[u.team] += 1
				await m.get_tree().process_frame
