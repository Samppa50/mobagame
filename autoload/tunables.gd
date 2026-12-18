extends Node
## Every balance and yell constant lives here, plus the map definitions and
## the walkability / routing helpers that read them.

const TEAM_SIZE := 5
const MAX_PLAYERS := TEAM_SIZE * 2   # humans and bots together
const DEV_PORT := 24565
const LOBBY_TAG := "yellmoba"

# --- Yell damage -----------------------------------------------------------
const YELL_DB_MIN := -40.0   # at or below this loudness: 1.0x
const YELL_DB_MAX := -6.0    # at or above this loudness: YELL_MULT_MAX
const YELL_MULT_MAX := 2.0
const YELL_WINDOW_MS := 300  # "moment of hit" = loudest voice in this window
const HEAR_RANGE := 24.0     # proximity voice cut-off, world units

# --- Maps --------------------------------------------------------------------
## Both maps are drawn up in their original, smaller coordinates and enlarged
## by this factor (see _s and _r). Path widths and tower offsets are not scaled.
const MAP_SCALE := 1.4
const BASE_DEPTH := 13.0 * MAP_SCALE   # paved base strip at each end of the single lane

## Built in _init. Each map is a Dictionary:
##   rects   walkable Rect2s in (x, z)
##   paths   walkable thick polylines: {pts, half, kind = lane | jungle | river}
##   bases   one Rect2 per team (drawn in team colours)
##   lanes   minion routes, each a polyline from team 0's side to team 1's
##   river   {pts, half} for drawing
##   cores / spawns   one position per team
##   towers  {team, lane, tier, pos}; tier 0 is the outer tower
##   nodes   junctions used to route around blocked ground
##   camps   {pos, size} jungle monster camps; size is a key of MONSTERS
##   blocked sample points that must not be walkable (for the selftest)
var maps := []
var map_index := 0:          # set by Net.begin_match on every peer
	set(value):
		map_index = clampi(value, 0, maxi(maps.size() - 1, 0))
		_cache_map()

var _rects := []             # Rect2
var _segs := []              # [Vector2 a, Vector2 b, float half width]
var _nodes := []             # Vector3
var _links := []             # per node: [[other node index, distance], ...]

# --- Heroes ------------------------------------------------------------------
const HERO_RESPAWN := 8.0
const HERO_REGEN := 4.0           # hp per second, always
const CALM_AFTER := 5.0           # seconds without dealing or taking damage
const CALM_REGEN := 0.025         # extra share of max hp per second once calm
const FOUNTAIN_RADIUS := 9.0      # around the team spawn point
const FOUNTAIN_REGEN := 0.15      # share of max hp per second when calm at the fountain

# --- Fog of war ----------------------------------------------------------------
## How far each kind of unit sees. Enemy heroes and minions outside every
## allied unit's sight are hidden; towers and cores are always shown.
## "shot" is a hero's projectile in flight: it lights up what it passes.
const SIGHT := {"hero": 16.0, "minion": 9.0, "tower": 15.0, "core": 13.0, "shot": 6.0}
const FOG_MAX_EYES := 64

## Each hero has four abilities, on Q, W, E and R (the ultimate).
const SLOTS := ["q", "w", "e", "r"]
const ARMOR_MAX := 0.75

## Ability types: shot (line projectile), slam (damage around self),
## dash (leap to a point, damage on landing), blink (teleport),
## heal (restore allies around self), blast (damage around a point in range),
## volley (a fan of shots), drain (damage around self, healing the caster by
## "leech" of it), buff (temporary "stats" for "time" seconds, on self or, with
## a "radius", on allied heroes around). A shot with "pierce" passes through
## everything it hits. "level" is the hero level an ability unlocks at.
## All damage and healing is yell-scaled.
## Buff stats: speed, haste, power (as for items) and armor (share of damage ignored).
## "build" is the order in which a bot playing the hero buys items (Tune.ITEMS indices).
const HEROES := [
	{
		"name": "Roarer", "role": "Ranged all-rounder", "shape": "caster",
		"build": [0, 5, 4, 9, 2, 7],
		"hp": 600.0, "mana": 300.0, "speed": 7.0, "range": 6.5, "atk_cd": 0.8, "dmg": 50.0,
		"accent": Color(1.0, 0.75, 0.2),
		"q": {"name": "Sonic Bolt", "type": "shot", "cd": 5.0, "mana": 50.0, "dmg": 110.0, "range": 14.0, "speed": 26.0, "radius": 0.9},
		"w": {"name": "Shockwave", "type": "slam", "cd": 8.0, "mana": 70.0, "dmg": 90.0, "radius": 4.0},
		"e": {"name": "Echo Step", "type": "buff", "cd": 12.0, "mana": 50.0, "time": 4.0, "stats": {"speed": 3.0, "haste": 0.3}},
		"r": {"name": "Stadium Roar", "type": "volley", "cd": 40.0, "mana": 120.0, "level": 3, "dmg": 100.0, "count": 5, "spread": 40.0, "range": 13.0, "speed": 28.0, "radius": 0.9},
	},
	{
		"name": "Bruiser", "role": "Melee tank", "shape": "tank",
		"build": [0, 1, 7, 8, 2, 6],
		"hp": 900.0, "mana": 250.0, "speed": 7.5, "range": 2.2, "atk_cd": 0.7, "dmg": 60.0,
		"accent": Color(0.75, 0.75, 0.8),
		"q": {"name": "Leap", "type": "dash", "cd": 7.0, "mana": 50.0, "dmg": 80.0, "range": 9.0, "radius": 2.8},
		"w": {"name": "Ground Pound", "type": "slam", "cd": 6.0, "mana": 60.0, "dmg": 110.0, "radius": 4.5},
		"e": {"name": "Brace", "type": "buff", "cd": 14.0, "mana": 50.0, "time": 4.0, "stats": {"armor": 0.5}},
		"r": {"name": "Feeding Frenzy", "type": "drain", "cd": 45.0, "mana": 110.0, "level": 3, "dmg": 180.0, "radius": 5.5, "leech": 0.6},
	},
	{
		"name": "Longshot", "role": "Fragile sniper", "shape": "sniper",
		"build": [1, 3, 8, 6, 2, 5],
		"hp": 450.0, "mana": 280.0, "speed": 6.5, "range": 9.5, "atk_cd": 1.1, "dmg": 65.0,
		"accent": Color(0.6, 1.0, 0.5),
		"q": {"name": "Piercing Cry", "type": "shot", "cd": 7.0, "mana": 70.0, "dmg": 160.0, "range": 24.0, "speed": 42.0, "radius": 0.7},
		"w": {"name": "Blink", "type": "blink", "cd": 9.0, "mana": 60.0, "range": 8.0},
		"e": {"name": "Flare Burst", "type": "blast", "cd": 9.0, "mana": 60.0, "dmg": 100.0, "range": 11.0, "radius": 3.0},
		"r": {"name": "Last Word", "type": "shot", "cd": 45.0, "mana": 120.0, "level": 3, "dmg": 300.0, "range": 32.0, "speed": 55.0, "radius": 1.1, "pierce": true},
	},
	{
		"name": "Chanter", "role": "Healer", "shape": "healer",
		"build": [0, 5, 4, 9, 7, 2],
		"hp": 550.0, "mana": 350.0, "speed": 7.0, "range": 6.0, "atk_cd": 0.9, "dmg": 40.0,
		"accent": Color(0.5, 1.0, 0.9),
		"q": {"name": "Hymn Bolt", "type": "shot", "cd": 5.0, "mana": 45.0, "dmg": 90.0, "range": 13.0, "speed": 24.0, "radius": 0.9},
		"w": {"name": "Mending Chorus", "type": "heal", "cd": 10.0, "mana": 90.0, "amount": 120.0, "radius": 5.5},
		"e": {"name": "Battle Hymn", "type": "buff", "cd": 16.0, "mana": 70.0, "time": 5.0, "radius": 6.0, "stats": {"haste": 0.3, "power": 0.2}},
		"r": {"name": "Grand Chorus", "type": "heal", "cd": 50.0, "mana": 130.0, "level": 3, "amount": 350.0, "radius": 8.0},
	},
	{
		"name": "Howler", "role": "Melee skirmisher", "shape": "skirmisher",
		"build": [1, 3, 6, 8, 2, 7],
		"hp": 650.0, "mana": 260.0, "speed": 8.0, "range": 2.4, "atk_cd": 0.6, "dmg": 52.0,
		"accent": Color(0.75, 0.45, 1.0),
		"q": {"name": "Pounce", "type": "dash", "cd": 6.0, "mana": 45.0, "dmg": 90.0, "range": 10.0, "radius": 2.2},
		"w": {"name": "Snarl", "type": "slam", "cd": 5.0, "mana": 45.0, "dmg": 80.0, "radius": 3.8},
		"e": {"name": "Blood Scent", "type": "buff", "cd": 13.0, "mana": 50.0, "time": 4.0, "stats": {"speed": 2.5, "haste": 0.4}},
		"r": {"name": "Pack Howl", "type": "drain", "cd": 40.0, "mana": 100.0, "level": 3, "dmg": 190.0, "radius": 4.5, "leech": 0.4},
	},
	{
		"name": "Drummer", "role": "Area mage", "shape": "drummer",
		"build": [4, 5, 0, 9, 2, 7],
		"hp": 520.0, "mana": 380.0, "speed": 6.8, "range": 7.0, "atk_cd": 1.0, "dmg": 45.0,
		"accent": Color(1.0, 0.5, 0.3),
		"q": {"name": "Drum Roll", "type": "blast", "cd": 5.0, "mana": 55.0, "dmg": 120.0, "range": 12.0, "radius": 2.8},
		"w": {"name": "Backbeat", "type": "slam", "cd": 9.0, "mana": 65.0, "dmg": 100.0, "radius": 4.5},
		"e": {"name": "Crescendo", "type": "buff", "cd": 15.0, "mana": 60.0, "time": 5.0, "stats": {"power": 0.35}},
		"r": {"name": "Thunderclap", "type": "blast", "cd": 45.0, "mana": 140.0, "level": 3, "dmg": 320.0, "range": 14.0, "radius": 5.0},
	},
	{
		"name": "Warden", "role": "Ranged protector", "shape": "warden",
		"build": [0, 7, 4, 5, 2, 9],
		"hp": 780.0, "mana": 300.0, "speed": 6.8, "range": 5.0, "atk_cd": 0.95, "dmg": 48.0,
		"accent": Color(1.0, 0.55, 0.75),
		"q": {"name": "Rebuke", "type": "shot", "cd": 6.0, "mana": 50.0, "dmg": 100.0, "range": 11.0, "speed": 22.0, "radius": 1.2},
		"w": {"name": "Bulwark", "type": "buff", "cd": 15.0, "mana": 70.0, "time": 4.0, "radius": 6.0, "stats": {"armor": 0.35}},
		"e": {"name": "Rally Step", "type": "dash", "cd": 10.0, "mana": 55.0, "dmg": 60.0, "range": 7.0, "radius": 3.0},
		"r": {"name": "Judgement", "type": "slam", "cd": 45.0, "mana": 120.0, "level": 3, "dmg": 220.0, "radius": 6.5},
	},
	{
		"name": "Banshee", "role": "Burst caster", "shape": "wraith",
		"build": [5, 4, 0, 9, 2, 6],
		"hp": 480.0, "mana": 340.0, "speed": 7.2, "range": 7.5, "atk_cd": 0.9, "dmg": 48.0,
		"accent": Color(1.0, 0.35, 0.85),
		"q": {"name": "Wail", "type": "volley", "cd": 6.0, "mana": 60.0, "dmg": 70.0, "count": 3, "spread": 24.0, "range": 12.0, "speed": 30.0, "radius": 0.8},
		"w": {"name": "Fade", "type": "blink", "cd": 10.0, "mana": 60.0, "range": 7.0},
		"e": {"name": "Soul Sip", "type": "drain", "cd": 9.0, "mana": 65.0, "dmg": 90.0, "radius": 4.0, "leech": 0.5},
		"r": {"name": "Death Knell", "type": "shot", "cd": 45.0, "mana": 130.0, "level": 3, "dmg": 260.0, "range": 26.0, "speed": 40.0, "radius": 1.6, "pierce": true},
	},
]


func hero_def(index: int) -> Dictionary:
	return HEROES[clampi(index, 0, HEROES.size() - 1)]

# --- Levels and experience -------------------------------------------------------
## When a unit dies, its xp is split between the heroes of the side that
## killed it standing within XP_RANGE (the hero who struck the blow always
## shares). A fallen tower gives its xp to every hero on the enemy team.
const MAX_LEVEL := 10
const XP_BASE := 100.0            # xp from level 1 to 2
const XP_STEP := 60.0             # extra xp needed for each level after that
const XP_RANGE := 16.0
const XP_MINION := 30.0
const XP_HERO := 120.0
const XP_HERO_PER_LEVEL := 30.0   # extra for each level of the victim
const XP_TOWER := 150.0
const LEVEL_HP := 0.08            # share of base health gained per level
const LEVEL_DMG := 0.06           # share of base attack damage gained per level
const LEVEL_POWER := 0.05         # ability power gained per level
const RESPAWN_PER_LEVEL := 1.5    # seconds added to the respawn timer per level

# --- Mana ----------------------------------------------------------------------------
## Abilities cost mana (each ability's "mana"); a hero's pool is its "mana".
const MANA_REGEN := 5.0           # mana per second, always
const LEVEL_MANA := 0.08          # share of base mana gained per level
const FOUNTAIN_MANA := 0.2        # share of max mana per second at the fountain


func xp_needed(level: int) -> float:
	return XP_BASE + XP_STEP * (level - 1)

# --- Gold and items ------------------------------------------------------------
const START_GOLD := 300
const GOLD_PER_SEC := 2.0         # passive income for every hero
const GOLD_MINION := 22           # to the hero landing the killing blow
const GOLD_HERO := 200            # to the hero landing the killing blow
const GOLD_TOWER := 150           # to every hero on the team that destroyed it
const SELL_REFUND := 0.5          # share of the price returned when selling
const ITEM_SLOTS := 6
const CDR_MAX := 0.4

## Bought at the team fountain (or while dead). Stats, all additive:
##   hp      max health            regen     hp per second
##   dmg     basic attack damage   haste     attack speed (0.25 = +25%)
##   power   ability damage and healing (0.2 = +20%)
##   cdr     cooldown reduction (0.15 = 15%, capped at CDR_MAX)
##   speed   move speed            lifesteal share of basic attack damage healed
##   mana    max mana
const ITEMS := [
	{"name": "Throat Lozenge", "cost": 250, "color": Color(0.45, 0.85, 0.5), "stats": {"hp": 150.0, "regen": 3.0}},
	{"name": "Brass Knuckles", "cost": 300, "color": Color(0.9, 0.55, 0.3), "stats": {"dmg": 15.0}},
	{"name": "Running Shoes", "cost": 300, "color": Color(0.5, 0.75, 1.0), "stats": {"speed": 1.0}},
	{"name": "Metronome", "cost": 350, "color": Color(0.95, 0.85, 0.35), "stats": {"haste": 0.25}},
	{"name": "Tuning Fork", "cost": 350, "color": Color(0.6, 0.9, 0.95), "stats": {"cdr": 0.15, "mana": 150.0}},
	{"name": "Amplifier", "cost": 400, "color": Color(0.8, 0.5, 1.0), "stats": {"power": 0.2}},
	{"name": "Leech Reed", "cost": 600, "color": Color(0.9, 0.35, 0.45), "stats": {"dmg": 10.0, "lifesteal": 0.15}},
	{"name": "Iron Lung", "cost": 700, "color": Color(0.3, 0.7, 0.4), "stats": {"hp": 400.0, "regen": 6.0}},
	{"name": "War Drum", "cost": 750, "color": Color(0.85, 0.4, 0.2), "stats": {"dmg": 35.0, "haste": 0.15}},
	{"name": "Stadium Speaker", "cost": 800, "color": Color(0.65, 0.35, 0.95), "stats": {"power": 0.45, "cdr": 0.1, "mana": 250.0}},
]


## "+150 health, +3 health regen" for an item's tooltip and shop row.
func item_text(index: int) -> String:
	var parts := PackedStringArray()
	var stats: Dictionary = ITEMS[index]["stats"]
	for key: String in stats:
		var v: float = stats[key]
		match key:
			"hp": parts.append("+%d health" % v)
			"regen": parts.append("+%d health regen" % v)
			"mana": parts.append("+%d mana" % v)
			"dmg": parts.append("+%d attack damage" % v)
			"haste": parts.append("+%d%% attack speed" % roundi(v * 100.0))
			"power": parts.append("+%d%% ability power" % roundi(v * 100.0))
			"cdr": parts.append("%d%% cooldown reduction" % roundi(v * 100.0))
			"speed": parts.append("+%.1f move speed" % v)
			"lifesteal": parts.append("%d%% lifesteal" % roundi(v * 100.0))
	return ", ".join(parts)

# --- Minions / structures ------------------------------------------------------
const WAVE_INTERVAL := 20.0
const WAVE_SIZE := 5
const MINION_HP := 150.0
const MINION_SPEED := 3.5
const MINION_DMG := 12.0
const MINION_CD := 1.0
const MINION_RANGE := 1.6
const MINION_AGGRO := 7.0
const TOWER_HP := 1600.0
## Longer than any hero's basic attack reaches a tower from (its "range" plus
## the tower's radius), so a tower can always answer a hero shooting at it.
const TOWER_RANGE := 12.0
## A tower holds a beam on one target. Its damage per second climbs from
## TOWER_DPS to TOWER_DPS_MAX over TOWER_RAMP seconds on the same target,
## and starts over when the beam moves to someone else.
const TOWER_DPS := 60.0
const TOWER_DPS_MAX := 260.0
const TOWER_RAMP := 4.0
const TOWER_TICK := 0.25          # seconds between damage ticks
const CORE_HP := 1500.0

# --- Jungle monsters -------------------------------------------------------------
## Neutral camps between the lanes (each map's "camps"). A monster stands at
## its camp until a hero hits it, fights back until that hero dies or drags it
## past its leash, then walks home and heals. The killing blow pays its gold.
const NEUTRAL := 2                # team number of monsters
const MONSTERS := {
	"small": {"name": "Grumbler", "hp": 420.0, "dmg": 20.0, "cd": 1.1, "gold": 45, "xp": 60.0, "scale": 1.0},
	"big": {"name": "Howler", "hp": 1100.0, "dmg": 45.0, "cd": 1.3, "gold": 130, "xp": 160.0, "scale": 1.6},
}
const MONSTER_RANGE := 1.6
const MONSTER_SPEED := 5.5
const MONSTER_LEASH := 11.0       # how far from its camp a monster will chase
const MONSTER_REGEN := 0.2        # share of max hp per second once it gives up
const MONSTER_RESPAWN := 45.0     # seconds after a camp is cleared


func _init() -> void:
	maps = [_single_lane(), _three_lanes()]
	_cache_map()


func yell_multiplier(db: float) -> float:
	var t := clampf(inverse_lerp(YELL_DB_MIN, YELL_DB_MAX, db), 0.0, 1.0)
	return lerpf(1.0, YELL_MULT_MAX, t)


# --- Map definitions ------------------------------------------------------------

static func _v(x: float, z: float) -> Vector3:
	return Vector3(x, 0.0, z)


## A map point given in design coordinates, enlarged by MAP_SCALE.
static func _s(x: float, z: float) -> Vector3:
	return Vector3(x * MAP_SCALE, 0.0, z * MAP_SCALE)


## A map rectangle given in design coordinates, enlarged by MAP_SCALE.
static func _r(x: float, z: float, w: float, d: float) -> Rect2:
	return Rect2(x * MAP_SCALE, z * MAP_SCALE, w * MAP_SCALE, d * MAP_SCALE)


## One straight lane along X with a base at each end.
func _single_lane() -> Dictionary:
	return {
		"name": "Single Lane", "style": "straight", "half_len": 44.0 * MAP_SCALE, "half_wid": 10.0 * MAP_SCALE,
		"rects": [_r(-44, -10, 88, 20)],
		"paths": [],
		"bases": [_r(-44, -10, 13, 20), _r(31, -10, 13, 20)],
		"lanes": [[_s(-25, 0), _s(25, 0)]],
		"river": {"pts": [_s(0, -10), _s(0, 10)], "half": 3.0},
		"cores": [_s(-36, 0), _s(36, 0)],
		"spawns": [_s(-42, 0), _s(42, 0)],
		"towers": [
			{"team": 0, "lane": 0, "tier": 0, "pos": _s(-22, 0)},
			{"team": 1, "lane": 0, "tier": 0, "pos": _s(22, 0)},
		],
		"nodes": [],
		"camps": [{"pos": _s(0, -8), "size": "small"}, {"pos": _s(0, 8), "size": "small"}],
		"blocked": [],
	}


## Square map with the bases in opposite corners (team 0 bottom-left, team 1
## top-right). Two side lanes hug the edges, the middle lane runs corner to
## corner, a river crosses on the other diagonal and jungle paths link the
## lanes in between. The layout is point-symmetric about the centre.
func _three_lanes() -> Dictionary:
	var top := [_s(-40, 26), _s(-40, -40), _s(26, -40)]
	var mid := [_s(-28, 28), _s(28, -28)]
	var bot := [_s(-26, 40), _s(40, 40), _s(40, -26)]
	var river := [_s(-40, -40), _s(40, 40)]
	var paths := [
		{"pts": top, "half": 5.0, "kind": "lane"},
		{"pts": mid, "half": 5.0, "kind": "lane"},
		{"pts": bot, "half": 5.0, "kind": "lane"},
		{"pts": river, "half": 4.0, "kind": "river"},
	]
	# Jungle paths from the middle of each side-lane leg to the middle lane.
	var jungle := [[_s(-40, -8), _s(-14, 14)], [_s(8, 40), _s(-14, 14)]]
	var nodes := [_s(0, 0), _s(-40, -40), _s(40, 40)]
	for team_sign in [1.0, -1.0]:
		for j in jungle:
			paths.append({"pts": [j[0] * team_sign, j[1] * team_sign], "half": 3.0, "kind": "jungle"})
			nodes.append(j[0] * team_sign)
		nodes.append(jungle[0][1] * team_sign)
		for start in [top[0], mid[0], bot[0]]:
			nodes.append(start * team_sign)
	# Team 0's towers, each a fixed step off the centre of its lane; team 1 mirrors them.
	var towers := []
	var blue := [
		[0, 1, _s(-40, 12) + _v(-2.5, 0)], [0, 0, _s(-40, -16) + _v(-2.5, 0)],
		[1, 1, _s(-19, 19) + _v(1.8, 1.8)], [1, 0, _s(-9, 9) + _v(1.8, 1.8)],
		[2, 1, _s(-12, 40) + _v(0, 2.5)], [2, 0, _s(16, 40) + _v(0, 2.5)],
	]
	for t in blue:
		towers.append({"team": 0, "lane": t[0], "tier": t[1], "pos": t[2]})
		towers.append({"team": 1, "lane": 2 - t[0], "tier": t[1], "pos": -t[2]})
	var bases := [_r(-50, 24, 26, 26), _r(24, -50, 26, 26)]
	return {
		"name": "Three Lanes", "style": "square", "half_len": 50.0 * MAP_SCALE, "half_wid": 50.0 * MAP_SCALE,
		"rects": bases,
		"paths": paths,
		"bases": bases,
		"lanes": [top, mid, bot],
		"river": {"pts": river, "half": 4.0},
		"cores": [_s(-40, 40), _s(40, -40)],
		"spawns": [_s(-46, 46), _s(46, -46)],
		"towers": towers,
		"nodes": nodes,
		# A Grumbler halfway along each jungle path, a Howler in each arm of the river.
		"camps": [
			{"pos": _s(-27, 3), "size": "small"}, {"pos": _s(-3, 27), "size": "small"},
			{"pos": _s(27, -3), "size": "small"}, {"pos": _s(3, -27), "size": "small"},
			{"pos": _s(-20, -20), "size": "big"}, {"pos": _s(20, 20), "size": "big"},
		],
		"blocked": [_s(-25, -12), _s(25, 12), _s(-5, -25)],
	}


# --- Map geometry -------------------------------------------------------------

func map() -> Dictionary:
	return maps[map_index]


func _cache_map() -> void:
	if maps.is_empty():
		return
	var m := map()
	_rects = m["rects"]
	_segs = []
	for path: Dictionary in m["paths"]:
		var pts: Array = path["pts"]
		for i in pts.size() - 1:
			_segs.append([Vector2(pts[i].x, pts[i].z), Vector2(pts[i + 1].x, pts[i + 1].z), path["half"]])
	_nodes = m["nodes"]
	_links = []
	for i in _nodes.size():
		var links := []
		for j in _nodes.size():
			if i != j and line_clear(_nodes[i], _nodes[j]):
				links.append([j, _nodes[i].distance_to(_nodes[j])])
		_links.append(links)


## Unit direction from a team's core toward the enemy core.
func forward(team: int) -> Vector3:
	if team > 1:
		return Vector3(0, 0, 1)  # neutral monsters face the camera
	var cores: Array = map()["cores"]
	return (cores[1 - team] - cores[team]).normalized()


func walkable(p: Vector3, eps := 0.02) -> bool:
	var q := Vector2(p.x, p.z)
	for r: Rect2 in _rects:
		if q.x >= r.position.x - eps and q.x <= r.end.x + eps and q.y >= r.position.y - eps and q.y <= r.end.y + eps:
			return true
	for s: Array in _segs:
		if Geometry2D.get_closest_point_to_segment(q, s[0], s[1]).distance_to(q) <= s[2] + eps:
			return true
	return false


## Nearest walkable point on the ground.
func clamp_to_map(p: Vector3) -> Vector3:
	if walkable(p, 0.0):
		return Vector3(p.x, 0.0, p.z)
	var q := Vector2(p.x, p.z)
	var best := q
	var best_d := INF
	for r: Rect2 in _rects:
		var c := Vector2(clampf(q.x, r.position.x, r.end.x), clampf(q.y, r.position.y, r.end.y))
		if c.distance_squared_to(q) < best_d:
			best = c
			best_d = c.distance_squared_to(q)
	for s: Array in _segs:
		var on: Vector2 = Geometry2D.get_closest_point_to_segment(q, s[0], s[1])
		var c: Vector2 = on + (q - on).normalized() * s[2]
		if c.distance_squared_to(q) < best_d:
			best = c
			best_d = c.distance_squared_to(q)
	return Vector3(best.x, 0.0, best.y)


## Distance from a point to the nearest walkable ground (0 when on it).
func clearance(p: Vector3) -> float:
	return Vector2(p.x, p.z).distance_to(Vector2(clamp_to_map(p).x, clamp_to_map(p).z))


## Distance on the ground from a point to a polyline.
func path_dist(p: Vector3, pts: Array) -> float:
	var q := Vector2(p.x, p.z)
	var best := INF
	for i in pts.size() - 1:
		var on := Geometry2D.get_closest_point_to_segment(q, Vector2(pts[i].x, pts[i].z), Vector2(pts[i + 1].x, pts[i + 1].z))
		best = minf(best, on.distance_to(q))
	return best


func nearest_lane(p: Vector3) -> int:
	var lanes: Array = map()["lanes"]
	var best := 0
	for i in lanes.size():
		if path_dist(p, lanes[i]) < path_dist(p, lanes[best]):
			best = i
	return best


func line_clear(a: Vector3, b: Vector3) -> bool:
	var steps := int(ceil(a.distance_to(b)))
	for i in range(1, steps):
		if not walkable(a.lerp(b, float(i) / steps), 0.1):
			return false
	return true


## Waypoints for walking from one walkable point to another: straight there
## when nothing is in the way, otherwise the shortest way through the map's
## junction nodes, with any corner that can be cut removed.
func route(from: Vector3, to: Vector3) -> Array:
	to = clamp_to_map(to)
	from = Vector3(from.x, 0.0, from.z)
	if _nodes.is_empty() or line_clear(from, to):
		return [to]
	var count := _nodes.size()
	var dist := []
	var prev := []
	var done := []
	var exit_cost := []
	for i in count:
		var node: Vector3 = _nodes[i]
		dist.append(from.distance_to(node) if line_clear(from, node) else INF)
		exit_cost.append(node.distance_to(to) if line_clear(node, to) else INF)
		prev.append(-1)
		done.append(false)
	var last := -1
	var best_total := INF
	while true:
		var cur := -1
		var cur_d := INF
		for i in count:
			if not done[i] and dist[i] < cur_d:
				cur = i
				cur_d = dist[i]
		if cur == -1:
			break
		done[cur] = true
		if cur_d + exit_cost[cur] < best_total:
			best_total = cur_d + exit_cost[cur]
			last = cur
		for link: Array in _links[cur]:
			if cur_d + link[1] < dist[link[0]]:
				dist[link[0]] = cur_d + link[1]
				prev[link[0]] = cur
	if last == -1:
		return [to]
	var pts := [to]
	while last != -1:
		pts.push_front(_nodes[last])
		last = prev[last]
	pts.push_front(from)
	var k := 0
	while k + 2 < pts.size():
		if line_clear(pts[k], pts[k + 2]):
			pts.remove_at(k + 1)
		else:
			k += 1
	return pts.slice(1)


func team_color(team: int) -> Color:
	if team > 1:
		return Color(0.95, 0.7, 0.25)  # neutral
	return Color(0.25, 0.55, 1.0) if team == 0 else Color(1.0, 0.32, 0.25)


func team_name(team: int) -> String:
	return "Blue" if team == 0 else "Red"
