extends VBoxContainer
## The settings list (volumes, display, input), bound to Prefs. Shown from the
## main menu and from the in-match menu; every change applies and saves at once.

const Style := preload("res://ui/style.gd")

var _boxes := {}  # setting key -> CheckBox


func _ready() -> void:
	Prefs.changed.connect(_on_changed)
	add_theme_constant_override("separation", 8)
	custom_minimum_size = Vector2(420, 0)
	add_child(Style.heading("Sound"))
	_slider("Master volume", "master")
	_slider("Sound effects", "sfx")
	_slider("Music", "music")
	_slider("Voice chat", "voice")
	add_child(HSeparator.new())
	add_child(Style.heading("Display"))
	_check("Fullscreen  (F11)", "fullscreen")
	_check("Show frame rate", "show_fps")
	_check("Camera shake", "shake")
	add_child(HSeparator.new())
	add_child(Style.heading("Controls"))
	_check("Quick cast: aimed abilities fire on key press, without the aim preview", "quick_cast")
	_check("Free camera pans at the screen edges", "edge_pan")


func _slider(caption: String, key: String) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	add_child(row)
	var label := Style.label(caption, 14)
	label.custom_minimum_size = Vector2(140, 0)
	row.add_child(label)
	var slider := HSlider.new()
	slider.min_value = 0.0
	slider.max_value = 1.0
	slider.step = 0.05
	slider.value = float(Prefs.get_value(key))
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.focus_mode = Control.FOCUS_NONE
	row.add_child(slider)
	var value := Style.label("", 13, Style.DIM)
	value.custom_minimum_size = Vector2(44, 0)
	value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(value)
	var show := func(v: float) -> void: value.text = "%d%%" % roundi(v * 100.0)
	show.call(slider.value)
	slider.value_changed.connect(func(v: float) -> void:
		Prefs.set_value(key, v)
		show.call(v))
	# Let go of the effects slider and you hear how loud it now is.
	if key == "sfx" or key == "master":
		slider.drag_ended.connect(func(_moved: bool) -> void: Sfx.play("coin"))


func _check(caption: String, key: String) -> void:
	var box := CheckBox.new()
	box.text = caption
	box.button_pressed = bool(Prefs.get_value(key))
	box.focus_mode = Control.FOCUS_NONE
	box.toggled.connect(func(on: bool) -> void: Prefs.set_value(key, on))
	add_child(box)
	_boxes[key] = box


## Fullscreen can also change through F11 while this is open.
func _on_changed(key: String) -> void:
	if _boxes.has(key):
		_boxes[key].set_pressed_no_signal(bool(Prefs.get_value(key)))
