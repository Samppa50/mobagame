extends Node
## Player settings, kept in user://settings.cfg: volumes, display and input
## options. Also owns the audio buses ("SFX", "Voice", "Music") so that each
## can be turned down on its own.
## Read with Prefs.get_value(key); change with Prefs.set_value(key, value),
## which applies and saves at once.

signal changed(key: String)

const PATH := "user://settings.cfg"
const SECTION := "settings"
## Level of each bus when its slider is at 100%.
const BUSES := {"SFX": -6.0, "Voice": 0.0, "Music": -12.0}
const BUS_KEYS := {"SFX": "sfx", "Voice": "voice", "Music": "music"}

const DEFAULTS := {
	"master": 0.8,          # 0..1 sliders
	"sfx": 0.8,
	"voice": 1.0,
	"music": 0.5,
	"fullscreen": false,
	"show_fps": false,
	"quick_cast": false,    # aimed abilities fire on key press, without the aim preview
	"edge_pan": true,       # free camera pans when the mouse touches a screen edge
	"shake": true,          # camera shake on heavy hits
}

var values := {}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	for bus_name: String in BUSES:
		if AudioServer.get_bus_index(bus_name) == -1:
			AudioServer.add_bus()
			AudioServer.set_bus_name(AudioServer.bus_count - 1, bus_name)
	values = DEFAULTS.duplicate()
	var file := ConfigFile.new()
	if file.load(PATH) == OK:
		for key: String in DEFAULTS:
			var stored: Variant = file.get_value(SECTION, key, DEFAULTS[key])
			# A hand-edited or outdated file must not smuggle in a wrong type.
			if typeof(stored) == typeof(DEFAULTS[key]) or (stored is int and DEFAULTS[key] is float):
				values[key] = stored
	_apply()


func get_value(key: String) -> Variant:
	return values.get(key, DEFAULTS.get(key))


func set_value(key: String, value: Variant) -> void:
	if not DEFAULTS.has(key) or values.get(key) == value:
		return
	values[key] = value
	_apply()
	_save()
	changed.emit(key)


func _save() -> void:
	var file := ConfigFile.new()
	for key: String in values:
		file.set_value(SECTION, key, values[key])
	file.save(PATH)


func _apply() -> void:
	_set_bus("Master", float(values["master"]), 0.0)
	for bus_name: String in BUSES:
		_set_bus(bus_name, float(values[BUS_KEYS[bus_name]]), BUSES[bus_name])
	# Headless runs (tests) and movie renders have no window to resize.
	if DisplayServer.get_name() == "headless" or OS.has_feature("movie"):
		return
	var want := DisplayServer.WINDOW_MODE_FULLSCREEN if values["fullscreen"] else DisplayServer.WINDOW_MODE_WINDOWED
	var now := DisplayServer.window_get_mode()
	var is_full := now == DisplayServer.WINDOW_MODE_FULLSCREEN or now == DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN
	if is_full != bool(values["fullscreen"]):
		DisplayServer.window_set_mode(want)


func _set_bus(bus_name: String, level: float, base_db: float) -> void:
	var bus := AudioServer.get_bus_index(bus_name)
	if bus == -1:
		return
	AudioServer.set_bus_mute(bus, level <= 0.001)
	AudioServer.set_bus_volume_db(bus, base_db + linear_to_db(clampf(level, 0.001, 1.0)))


## F11 or Alt+Enter toggles fullscreen from anywhere in the game.
func _unhandled_key_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo \
			and (event.keycode == KEY_F11 or (event.keycode == KEY_ENTER and event.alt_pressed)):
		set_value("fullscreen", not values["fullscreen"])
		get_viewport().set_input_as_handled()
