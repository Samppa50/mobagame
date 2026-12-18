extends CanvasLayer
## In-match HUD: score bar, the hero panel (health, yell meter, abilities,
## stats, items, gold), the shop, the minimap, and respawn / result messages.

const Style := preload("res://ui/style.gd")
const Options := preload("res://ui/options.gd")

const GOLD_COLOR := Color(1.0, 0.84, 0.25)


## A small drawn box: an ability with its cooldown, or an item slot.
class Tile extends Control:
	signal clicked(button: int)

	var key := ""                          # corner label ("Q")
	var title := ""                        # centred text
	var title_size := 12
	var fill := Color(0.13, 0.14, 0.18)
	var cover := 0.0                       # 0..1 of the tile darkened (cooldown left)
	var big := ""                          # large centred text (seconds left)
	var corner := ""                       # top-right label (mana cost)
	var corner_color := Color.WHITE
	var icon := ""                         # ability type, drawn as a glyph
	var icon_color := Color.WHITE
	var armed := false                     # highlighted border (ability being aimed)
	var flash := 0.0                       # 1 -> 0 glow (cooldown just finished, or cast refused)
	var flash_color := Color.WHITE

	func _init() -> void:
		clip_contents = true

	func _draw() -> void:
		var box := Rect2(Vector2.ZERO, size)
		var font := get_theme_default_font()
		draw_rect(box, fill)
		if icon != "":
			_draw_icon(size * 0.5 + Vector2(0, 6), minf(size.x, size.y) * 0.27, icon_color)
		if title != "":
			draw_string(font, Vector2(2, size.y * 0.5 + title_size * 0.4), title, HORIZONTAL_ALIGNMENT_CENTER, size.x - 4, title_size, Color(1, 1, 1, 0.92))
		if cover >= 0.999:
			draw_rect(box, Color(0, 0, 0, 0.68))
		elif cover > 0.005:
			# Cooldown: a dark wedge that is eaten away clockwise from the top.
			var centre := size * 0.5
			var wedge := PackedVector2Array([centre])
			for i in 25:
				var angle := -PI * 0.5 + TAU * (1.0 - cover) + TAU * cover * i / 24.0
				wedge.append(centre + Vector2(cos(angle), sin(angle)) * size.length())
			draw_colored_polygon(wedge, Color(0, 0, 0, 0.68))
		if big != "":
			draw_string_outline(font, Vector2(0, size.y * 0.5 + 12), big, HORIZONTAL_ALIGNMENT_CENTER, size.x, 20, 5, Color(0, 0, 0, 0.8))
			draw_string(font, Vector2(0, size.y * 0.5 + 12), big, HORIZONTAL_ALIGNMENT_CENTER, size.x, 20)
		if key != "":
			draw_string(font, Vector2(6, 16), key, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color(1.0, 0.84, 0.25))
		if corner != "":
			draw_string(font, Vector2(0, 16), corner, HORIZONTAL_ALIGNMENT_RIGHT, size.x - 6, 13, corner_color)
		if flash > 0.0:
			draw_rect(box, Color(flash_color, flash * 0.45))
		draw_rect(box, Color(1.0, 0.84, 0.25) if armed else Color(0.42, 0.45, 0.52), false, 2.5 if armed else 1.5)

	## One glyph per ability type (see Tune.HEROES), centred on c with radius r.
	func _draw_icon(c: Vector2, r: float, col: Color) -> void:
		var w := maxf(2.0, r * 0.24)
		match icon:
			"shot":
				draw_line(c + Vector2(-r, 0), c + Vector2(r * 0.35, 0), col, w, true)
				draw_colored_polygon(PackedVector2Array([c + Vector2(r, 0), c + Vector2(r * 0.25, -r * 0.55), c + Vector2(r * 0.25, r * 0.55)]), col)
			"volley":
				for turn: float in [-0.5, 0.0, 0.5]:
					var tip := c + Vector2(-r, 0) + Vector2(cos(turn), sin(turn)) * r * 1.9
					draw_line(c + Vector2(-r, 0), tip, col, w * 0.8, true)
					draw_circle(tip, w * 0.9, col)
			"slam":
				draw_arc(c, r, 0.0, TAU, 32, col, w, true)
				draw_arc(c, r * 0.55, 0.0, TAU, 24, col, w * 0.8, true)
				draw_circle(c, r * 0.16, col)
			"blast":
				draw_circle(c, r * 0.42, col)
				for i in 8:
					var ray := Vector2(cos(i * TAU / 8.0), sin(i * TAU / 8.0))
					draw_line(c + ray * r * 0.62, c + ray * r, col, w * 0.8, true)
			"dash":
				for dx: float in [-r * 0.5, r * 0.3]:
					draw_polyline(PackedVector2Array([c + Vector2(dx - r * 0.35, -r * 0.75), c + Vector2(dx + r * 0.35, 0), c + Vector2(dx - r * 0.35, r * 0.75)]), col, w, true)
			"blink":
				var star := PackedVector2Array()
				for i in 8:
					var reach := r if i % 2 == 0 else r * 0.3
					star.append(c + Vector2(cos(i * TAU / 8.0 - PI * 0.5), sin(i * TAU / 8.0 - PI * 0.5)) * reach)
				draw_colored_polygon(star, col)
			"heal":
				draw_rect(Rect2(c + Vector2(-r * 0.25, -r * 0.9), Vector2(r * 0.5, r * 1.8)), col)
				draw_rect(Rect2(c + Vector2(-r * 0.9, -r * 0.25), Vector2(r * 1.8, r * 0.5)), col)
			"drain":
				draw_circle(c + Vector2(0, r * 0.3), r * 0.62, col)
				draw_colored_polygon(PackedVector2Array([c + Vector2(0, -r), c + Vector2(-r * 0.52, r * 0.05), c + Vector2(r * 0.52, r * 0.05)]), col)
			"buff":
				draw_colored_polygon(PackedVector2Array([c + Vector2(0, -r), c + Vector2(-r * 0.8, -r * 0.05), c + Vector2(r * 0.8, -r * 0.05)]), col)
				draw_rect(Rect2(c + Vector2(-r * 0.28, -r * 0.1), Vector2(r * 0.56, r * 1.0)), col)

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed:
			clicked.emit(event.button_index)
			accept_event()


var match_node: Node

var _hp: ProgressBar
var _hp_text: Label
var _xp: ProgressBar
var _xp_text: Label
var _mana: ProgressBar
var _mana_text: Label
var _info: PanelContainer   # ability details, shown while hovering an ability tile
var _info_text: RichTextLabel
var hover_slot := -1        # ability slot under the mouse, or -1 (the match previews it)
var menu_open := false      # the Esc menu is up; the match ignores game input meanwhile
var _menu: Control
var _leave: Button
var _leave_armed := false
var _veil: ColorRect        # low-health and death screen effect
var _veil_dead := 0.0
var _banner: VBoxContainer  # announcement under the score bar
var _banner_head: Label
var _banner_sub: Label
var _banner_tween: Tween
var _feed: VBoxContainer    # recent kills, top right
var _was_ready := [true, true, true, true]
var _board_forced := false  # scoreboard held open (tests/demo.gd)
var _hero_panel: PanelContainer
var _cam_note: Label
var _range: Button
var _board: PanelContainer
var _board_text: RichTextLabel
var _yell: ProgressBar
var _yell_text: Label
var _center: Label
var _fps: Label
var _score := []          # one Label per team
var _clock: Label
var _kda: Label
var _name: Label
var _role: Label
var _stats: Label
var _abilities := []      # Tile for Q and W
var _slots := []          # Tile per item slot
var _gold: Label
var _shop: PanelContainer
var _shop_note: Label
var _buy := []            # Button per Tune.ITEMS entry


func _ready() -> void:
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	# Under everything else: the screen drains of colour while dead and its
	# edges redden at low health.
	_veil = ColorRect.new()
	_veil.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_veil.visible = false
	var veil_mat := ShaderMaterial.new()
	veil_mat.shader = Shader.new()
	veil_mat.shader.code = VEIL_SHADER
	_veil.material = veil_mat
	root.add_child(_veil)
	_veil.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_build_top(root)
	_build_panel(root)
	_build_shop(root)
	_build_board(root)
	_build_info(root)

	_center = Label.new()
	_center.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_center.add_theme_font_size_override("font_size", 48)
	_center.add_theme_constant_override("outline_size", 12)
	_center.add_theme_color_override("font_outline_color", Color.BLACK)
	_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_center)
	_center.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_center.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_center.grow_vertical = Control.GROW_DIRECTION_BOTH

	var minimap := preload("res://ui/minimap.gd").new()
	minimap.match_node = match_node
	root.add_child(minimap)
	minimap.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT, Control.PRESET_MODE_MINSIZE, 12)
	minimap.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	minimap.grow_vertical = Control.GROW_DIRECTION_BEGIN

	var help := _label("Esc  menu and controls      Tab  scoreboard      B  shop" \
		+ ("      V  fake yell (local test)" if Net.dev_mode else ""), 13, Color(1, 1, 1, 0.55))
	help.add_theme_constant_override("outline_size", 4)
	help.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.7))
	help.position = Vector2(12, 8)
	root.add_child(help)

	_fps = _label("", 13, Color(0.6, 1.0, 0.6, 0.8))
	_fps.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	root.add_child(_fps)
	_fps.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_MINSIZE, 8)
	_fps.grow_horizontal = Control.GROW_DIRECTION_BEGIN

	_feed = VBoxContainer.new()
	_feed.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_feed.add_theme_constant_override("separation", 2)
	root.add_child(_feed)
	_feed.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_MINSIZE, 12)
	_feed.offset_top = 30.0
	_feed.grow_horizontal = Control.GROW_DIRECTION_BEGIN

	_build_menu(root)


const VEIL_SHADER := "
shader_type canvas_item;
uniform sampler2D screen : hint_screen_texture, filter_linear;
uniform float danger = 0.0;
uniform float dead = 0.0;

void fragment() {
	vec3 scene = texture(screen, SCREEN_UV).rgb;
	float grey = dot(scene, vec3(0.299, 0.587, 0.114));
	vec3 col = mix(scene, vec3(grey) * vec3(0.62, 0.66, 0.78), dead);
	float edge = smoothstep(0.3, 0.8, distance(UV, vec2(0.5)));
	col = mix(col, vec3(0.75, 0.02, 0.02), edge * danger * 0.6);
	COLOR = vec4(col, 1.0);
}
"


# --- Announcements -----------------------------------------------------------------

## A headline under the score bar that fades after a few seconds.
func show_banner(head: String, sub: String, color: Color) -> void:
	_banner_head.text = head
	_banner_head.add_theme_color_override("font_color", color)
	_banner_sub.text = sub
	_banner_sub.visible = sub != ""
	if _banner_tween != null:
		_banner_tween.kill()
	_banner.modulate.a = 0.0
	_banner_tween = create_tween()
	_banner_tween.tween_property(_banner, "modulate:a", 1.0, 0.12)
	_banner_tween.tween_interval(2.8)
	_banner_tween.tween_property(_banner, "modulate:a", 0.0, 0.6)


## One BBCode line in the kill feed, top right. Lines expire on their own.
func add_feed(bbcode: String) -> void:
	var line := RichTextLabel.new()
	line.bbcode_enabled = true
	line.fit_content = true
	line.scroll_active = false
	line.autowrap_mode = TextServer.AUTOWRAP_OFF
	line.custom_minimum_size = Vector2(380, 0)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_theme_font_size_override("normal_font_size", 14)
	line.add_theme_constant_override("outline_size", 5)
	line.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	line.text = "[right]%s[/right]" % bbcode
	_feed.add_child(line)
	while _feed.get_child_count() > 5:
		var oldest := _feed.get_child(0)
		_feed.remove_child(oldest)
		oldest.queue_free()
	var tw := line.create_tween()
	tw.tween_interval(7.0)
	tw.tween_property(line, "modulate:a", 0.0, 0.8)
	tw.tween_callback(line.queue_free)


## The player pressed an ability that cannot be cast: its tile flashes red.
func deny(slot: int) -> void:
	_abilities[slot].flash = 1.0
	_abilities[slot].flash_color = Color(1.0, 0.3, 0.25)


# --- Menu (Esc) --------------------------------------------------------------------

## Options, the list of keys and the way out. The match keeps running behind it.
func _build_menu(root: Control) -> void:
	_menu = Control.new()
	_menu.theme = Style.theme()
	_menu.visible = false
	root.add_child(_menu)
	_menu.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var dim := ColorRect.new()
	dim.color = Color(0.0, 0.0, 0.02, 0.6)
	_menu.add_child(dim)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var center := CenterContainer.new()
	_menu.add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var panel := PanelContainer.new()
	center.add_child(panel)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 14)
	panel.add_child(col)
	col.add_child(Style.label("MENU", 26, Style.ACCENT))
	var halves := HBoxContainer.new()
	halves.add_theme_constant_override("separation", 24)
	col.add_child(halves)
	halves.add_child(Options.new())
	halves.add_child(VSeparator.new())
	var keys := VBoxContainer.new()
	keys.add_theme_constant_override("separation", 8)
	halves.add_child(keys)
	keys.add_child(Style.heading("Keys"))
	keys.add_child(Style.controls())
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	col.add_child(row)
	_leave = Button.new()
	_leave.focus_mode = Control.FOCUS_NONE
	_leave.pressed.connect(_leave_pressed)
	row.add_child(_leave)
	var gap := Control.new()
	gap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(gap)
	var resume := Button.new()
	resume.text = "Back to the match"
	resume.focus_mode = Control.FOCUS_NONE
	Style.primary(resume)
	resume.pressed.connect(_set_menu.bind(false))
	row.add_child(resume)


func _set_menu(open: bool) -> void:
	menu_open = open
	_menu.visible = open
	_leave_armed = false
	_leave.text = "End the match for everyone" if multiplayer.is_server() else "Leave the match"
	if open:
		_shop.visible = false
		match_node.aim_slot = -1


## Leaving takes two clicks, so a slip of the mouse does not end a match.
func _leave_pressed() -> void:
	if not _leave_armed:
		_leave_armed = true
		_leave.text = "Click again to confirm"
		return
	Net.quit_session()


# --- Construction ----------------------------------------------------------------

## Top centre: team kills either side of the match clock, own K / D / CS below.
func _build_top(root: Control) -> void:
	var top := _panel()
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(top)
	top.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE, 30)
	top.grow_horizontal = Control.GROW_DIRECTION_BOTH
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 0)
	top.add_child(col)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 18)
	col.add_child(row)
	for team in 2:
		var score := _label("0", 26, Tune.team_color(team).lightened(0.25))
		score.custom_minimum_size = Vector2(44, 0)
		score.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT if team == 0 else HORIZONTAL_ALIGNMENT_LEFT
		_score.append(score)
	_clock = _label("0:00", 20)
	_clock.custom_minimum_size = Vector2(64, 0)
	_clock.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	row.add_child(_score[0])
	row.add_child(_clock)
	row.add_child(_score[1])
	_kda = _label("", 13, Color(1, 1, 1, 0.75))
	_kda.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(_kda)
	_cam_note = _label("FREE CAMERA    arrows / screen edge: pan    Space: back to hero    Y: lock", 13, Color(1.0, 0.9, 0.5))
	_cam_note.add_theme_constant_override("outline_size", 4)
	_cam_note.add_theme_color_override("font_outline_color", Color.BLACK)
	root.add_child(_cam_note)
	_cam_note.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE, 108)
	_cam_note.grow_horizontal = Control.GROW_DIRECTION_BOTH

	_banner = VBoxContainer.new()
	_banner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_banner.add_theme_constant_override("separation", -2)
	_banner.modulate.a = 0.0
	root.add_child(_banner)
	_banner.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE, 134)
	_banner.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_banner_head = _label("", 30)
	_banner_sub = _label("", 17, Color(1, 1, 1, 0.9))
	for label: Label in [_banner_head, _banner_sub]:
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		label.add_theme_constant_override("outline_size", 8)
		label.add_theme_color_override("font_outline_color", Color.BLACK)
		_banner.add_child(label)


## Bottom centre: who you are, bars and abilities, items and gold.
func _build_panel(root: Control) -> void:
	var panel := _panel()
	_hero_panel = panel
	root.add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 10)
	panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	panel.add_child(row)

	# Left: hero name, role and current stats.
	var left := VBoxContainer.new()
	left.custom_minimum_size = Vector2(136, 0)
	left.add_theme_constant_override("separation", 0)
	row.add_child(left)
	_name = _label("", 18)
	left.add_child(_name)
	_role = _label("", 12, Color(1, 1, 1, 0.6))
	left.add_child(_role)
	_stats = _label("", 12, Color(0.85, 0.88, 0.95))
	left.add_child(_stats)
	_range = Button.new()
	_range.text = "Range [X]"
	_range.tooltip_text = "Show your basic attack range as a ring around your hero."
	_range.toggle_mode = true
	_range.focus_mode = Control.FOCUS_NONE
	_range.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_range.add_theme_font_size_override("font_size", 12)
	_range.toggled.connect(func(on: bool): match_node.show_range = on)
	left.add_child(_range)

	# Middle: yell meter, health, abilities.
	var mid := VBoxContainer.new()
	mid.custom_minimum_size = Vector2(292, 0)
	mid.add_theme_constant_override("separation", 5)
	row.add_child(mid)
	_yell = _bar(Color(1.0, 0.45, 0.1), 14)
	_yell.min_value = 1.0
	_yell.max_value = Tune.YELL_MULT_MAX
	_yell_text = _bar_text(_yell, 11)
	mid.add_child(_yell)
	_hp = _bar(Color(0.25, 0.75, 0.3), 24)
	_hp_text = _bar_text(_hp, 14)
	mid.add_child(_hp)
	_mana = _bar(Color(0.25, 0.5, 0.95), 16)
	_mana_text = _bar_text(_mana, 11)
	mid.add_child(_mana)
	_xp = _bar(Color(0.6, 0.45, 0.95), 12)
	_xp_text = _bar_text(_xp, 10)
	mid.add_child(_xp)
	var cast := HBoxContainer.new()
	cast.add_theme_constant_override("separation", 6)
	mid.add_child(cast)
	for key in ["Q", "W", "E", "R"]:
		var tile := Tile.new()
		tile.key = key
		tile.custom_minimum_size = Vector2(0, 58)
		tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cast.add_child(tile)
		tile.mouse_entered.connect(func(): hover_slot = _abilities.find(tile))
		tile.mouse_exited.connect(func(): if hover_slot == _abilities.find(tile): hover_slot = -1)
		_abilities.append(tile)

	# Right: item slots, gold, shop button.
	var right := VBoxContainer.new()
	right.add_theme_constant_override("separation", 5)
	row.add_child(right)
	var grid := GridContainer.new()
	grid.columns = 3
	grid.add_theme_constant_override("h_separation", 4)
	grid.add_theme_constant_override("v_separation", 4)
	right.add_child(grid)
	for i in Tune.ITEM_SLOTS:
		var slot := Tile.new()
		slot.title_size = 15
		slot.custom_minimum_size = Vector2(42, 34)
		slot.clicked.connect(_slot_clicked.bind(i))
		grid.add_child(slot)
		_slots.append(slot)
	var purse := HBoxContainer.new()
	purse.add_theme_constant_override("separation", 6)
	right.add_child(purse)
	_gold = _label("0 g", 18, GOLD_COLOR)
	_gold.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	purse.add_child(_gold)
	var open := Button.new()
	open.text = "Shop [B]"
	open.focus_mode = Control.FOCUS_NONE
	open.add_theme_font_size_override("font_size", 13)
	open.pressed.connect(_toggle_shop)
	purse.add_child(open)


## Left side, hidden until opened with B or the Shop button.
func _build_shop(root: Control) -> void:
	_shop = _panel()
	_shop.visible = false
	root.add_child(_shop)
	# Top left, so that even with every item listed it ends above the hero panel.
	_shop.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT, Control.PRESET_MODE_MINSIZE, 12)
	_shop.offset_top = 36.0
	var col := VBoxContainer.new()
	col.custom_minimum_size = Vector2(350, 0)
	col.add_theme_constant_override("separation", 4)
	_shop.add_child(col)
	var head := HBoxContainer.new()
	col.add_child(head)
	var title := _label("SHOP", 20, GOLD_COLOR)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	var close := Button.new()
	close.text = " X "
	close.focus_mode = Control.FOCUS_NONE
	close.pressed.connect(_toggle_shop)
	head.add_child(close)
	_shop_note = _label("", 12)
	col.add_child(_shop_note)
	for i in Tune.ITEMS.size():
		var item: Dictionary = Tune.ITEMS[i]
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		col.add_child(row)
		var swatch := ColorRect.new()
		swatch.color = item["color"]
		swatch.custom_minimum_size = Vector2(6, 0)
		swatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(swatch)
		var text := VBoxContainer.new()
		text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		text.add_theme_constant_override("separation", -2)
		row.add_child(text)
		text.add_child(_label(item["name"], 15))
		text.add_child(_label(Tune.item_text(i), 12, Color(1, 1, 1, 0.65)))
		var buy := Button.new()
		buy.text = "%d g" % item["cost"]
		buy.custom_minimum_size = Vector2(72, 0)
		buy.focus_mode = Control.FOCUS_NONE
		buy.pressed.connect(_buy_item.bind(i))
		row.add_child(buy)
		_buy.append(buy)


func _panel() -> PanelContainer:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.06, 0.09, 0.88)
	style.border_color = Color(0.36, 0.39, 0.47)
	style.set_border_width_all(1)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(10)
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", style)
	return panel


func _label(text: String, font_size: int, color := Color.WHITE) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


func _bar(color: Color, height: float) -> ProgressBar:
	var bar := ProgressBar.new()
	bar.show_percentage = false
	bar.step = 0.01
	bar.custom_minimum_size = Vector2(0, height)
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var fill := StyleBoxFlat.new()
	fill.bg_color = color
	bar.add_theme_stylebox_override("fill", fill)
	var back := StyleBoxFlat.new()
	back.bg_color = Color(0.1, 0.11, 0.14)
	bar.add_theme_stylebox_override("background", back)
	return bar


## A centred caption drawn over a bar.
func _bar_text(bar: ProgressBar, font_size: int) -> Label:
	var label := _label("", font_size)
	label.add_theme_constant_override("outline_size", 4)
	label.add_theme_color_override("font_outline_color", Color.BLACK)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	bar.add_child(label)
	label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return label


# --- Shop actions ------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_B and not menu_open:
			_toggle_shop()
		elif event.keycode == KEY_ESCAPE:
			# Esc backs out of whatever is in the way first, then opens the menu.
			if menu_open:
				_set_menu(false)
			elif match_node.aim_slot >= 0:
				match_node.aim_slot = -1
			elif _shop.visible:
				_shop.visible = false
			else:
				_set_menu(true)
			get_viewport().set_input_as_handled()


func _toggle_shop() -> void:
	_shop.visible = not _shop.visible


func _buy_item(index: int) -> void:
	var hero: Hero = match_node.my_hero()
	if hero != null and not match_node.over:
		match_node.command(hero, "cmd_buy", [index])


## Right-click an item slot to sell it.
func _slot_clicked(button: int, slot: int) -> void:
	var hero: Hero = match_node.my_hero()
	if button == MOUSE_BUTTON_RIGHT and hero != null and not match_node.over:
		match_node.command(hero, "cmd_sell", [slot])


# --- Per-frame refresh ---------------------------------------------------------------

func _process(delta: float) -> void:
	var mult := Voice.my_multiplier()
	_yell.value = mult
	_yell_text.text = "YELL  x%.1f" % mult
	_fps.visible = Prefs.get_value("show_fps")
	_fps.text = "%d FPS" % Engine.get_frames_per_second()
	_cam_note.visible = match_node.free_cam
	_board.visible = Input.is_key_pressed(KEY_TAB) or match_node.over or _board_forced
	_center.visible = not _board.visible  # the board carries the result itself
	# Once the match is decided, the result has the screen to itself.
	_hero_panel.visible = not match_node.over
	if match_node.over:
		_shop.visible = false
	if _board.visible:
		_refresh_board()
	_range.set_pressed_no_signal(match_node.show_range)
	var score := [0, 0]
	if match_node.units != null:
		for u in match_node.units.get_children():
			if u is Hero:
				score[u.team] += u.kills
	for team in 2:
		_score[team].text = str(score[team])
	var seconds := int(match_node.clock)
	_clock.text = "%d:%02d" % [floori(seconds / 60.0), seconds % 60]

	var hero: Hero = match_node.my_hero()
	if match_node.over:
		_center.text = "VICTORY" if match_node.winner == Net.my_team() else "DEFEAT"
	elif hero == null:
		_center.text = "Waiting for players..."
	elif hero.dead:
		_center.text = "Respawning in %d" % ceili(hero.respawn_left)
	else:
		_center.text = ""
	if hero == null:
		return

	# Screen effect: grey while dead, red edges that pulse when badly hurt.
	var hurt := 0.0
	if not hero.dead and not match_node.over:
		hurt = clampf((0.35 - hero.hp / hero.max_hp) / 0.35, 0.0, 1.0)
		hurt *= 0.75 + 0.25 * sin(Time.get_ticks_msec() / 160.0)
	_veil_dead = move_toward(_veil_dead, 1.0 if hero.dead and not match_node.over else 0.0, delta * 2.5)
	_veil.visible = hurt > 0.0 or _veil_dead > 0.0
	if _veil.visible:
		_veil.material.set_shader_parameter("danger", hurt)
		_veil.material.set_shader_parameter("dead", _veil_dead)

	_kda.text = "%d kills    %d deaths    %d minions" % [hero.kills, hero.deaths, hero.cs]
	_name.text = "%s  Lv %d" % [hero.def["name"], hero.level]
	var capped: bool = hero.level >= Tune.MAX_LEVEL
	_xp.max_value = Tune.xp_needed(hero.level)
	_xp.value = _xp.max_value if capped else hero.xp
	_xp_text.text = "MAX LEVEL" if capped else "XP  %d / %d" % [hero.xp, Tune.xp_needed(hero.level)]
	_role.text = hero.def["role"]
	_stats.text = "Attack  %d   (%.2f/s)\nPower  %d%%   CDR  %d%%\nSpeed  %.1f   Range  %.1f" % [
		hero.atk_dmg, 1.0 / hero.atk_interval, roundi(hero.power * 100.0), roundi(hero.cdr * 100.0),
		hero.move_speed, hero.def["range"]]
	_hp.max_value = hero.max_hp
	_hp.value = hero.hp
	_hp_text.text = "%d / %d" % [ceili(hero.hp), hero.max_hp]
	_mana.max_value = hero.max_mana
	_mana.value = hero.mana
	_mana_text.text = "%d / %d" % [hero.mana, hero.max_mana]
	_info.visible = hover_slot >= 0 and not menu_open
	if hover_slot >= 0:
		var about := _ability_text(hero, hover_slot)
		if _info_text.text != about:
			_info_text.text = about
	_gold.text = "%d g" % hero.gold

	for slot in _abilities.size():
		var tile: Tile = _abilities[slot]
		var spec := hero.ability(slot)
		var left: float = hero.cds[slot]
		var locked: bool = hero.level < spec.get("level", 1)
		var short: bool = hero.mana < spec["mana"]
		tile.icon = spec["type"]
		tile.icon_color = Color(hero.def["accent"], 0.35 if locked or short else 0.95)
		tile.cover = 1.0 if locked else left / hero.cooldown(slot)
		tile.big = ("Lv %d" % spec["level"]) if locked else (("%d" % ceili(left) if left >= 1.0 else "%.1f" % left) if left > 0.0 else "")
		tile.corner = "%d" % spec["mana"]
		tile.corner_color = Color(1.0, 0.45, 0.4) if short else Color(0.45, 0.7, 1.0)
		tile.fill = Color(0.2, 0.1, 0.12) if short else Color(0.13, 0.14, 0.18)
		tile.armed = slot == match_node.aim_slot
		# A white blink the moment an ability comes off cooldown.
		var ready_now: bool = left <= 0.0 and not locked
		if ready_now and not _was_ready[slot] and not hero.dead:
			tile.flash = 1.0
			tile.flash_color = Color.WHITE
		_was_ready[slot] = ready_now
		tile.flash = maxf(0.0, tile.flash - delta * 3.0)
		tile.queue_redraw()

	var open := hero.can_shop()
	for i in _slots.size():
		var tile: Tile = _slots[i]
		if i < hero.items.size():
			var item: Dictionary = Tune.ITEMS[hero.items[i]]
			tile.title = _initials(item["name"])
			tile.fill = item["color"].darkened(0.55)
			_tip(tile, "%s\n%s\nRight-click to sell for %d g (at the fountain)." % [
				item["name"], Tune.item_text(hero.items[i]), int(item["cost"] * Tune.SELL_REFUND)])
		else:
			tile.title = ""
			tile.fill = Color(0.1, 0.11, 0.14)
			_tip(tile, "Empty item slot")
		tile.queue_redraw()

	if _shop.visible:
		var full: bool = hero.items.size() >= Tune.ITEM_SLOTS
		if not open:
			_shop_note.text = "Return to your fountain to buy or sell."
			_shop_note.modulate = Color(1.0, 0.6, 0.35)
		elif full:
			_shop_note.text = "All %d item slots are full. Right-click a slot to sell." % Tune.ITEM_SLOTS
			_shop_note.modulate = Color(1.0, 0.6, 0.35)
		else:
			_shop_note.text = "Right-click one of your item slots to sell it for %d%%." % roundi(Tune.SELL_REFUND * 100.0)
			_shop_note.modulate = Color(1, 1, 1, 0.65)
		for i in _buy.size():
			_buy[i].disabled = not open or full or hero.gold < Tune.ITEMS[i]["cost"]


func _tip(control: Control, text: String) -> void:
	if control.tooltip_text != text:
		control.tooltip_text = text


func _initials(text: String) -> String:
	var out := ""
	for word in text.split(" ", false):
		out += word[0]
	return out


## Floats above the hero panel while the mouse is over an ability.
func _build_info(root: Control) -> void:
	_info = _panel()
	_info.visible = false
	_info.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_info)
	_info.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 188)
	_info.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_info.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_info_text = RichTextLabel.new()
	_info_text.bbcode_enabled = true
	_info_text.fit_content = true
	_info_text.scroll_active = false
	_info_text.custom_minimum_size = Vector2(340, 0)
	_info_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_info.add_child(_info_text)


## What an ability does, with its numbers as they are right now (after
## levels and items), as BBCode for the info panel.
func _ability_text(hero: Hero, slot: int) -> String:
	var spec := hero.ability(slot)
	var what := ""
	var facts := PackedStringArray()
	var scaled := true
	match spec["type"]:
		"shot":
			what = "Fires a bolt toward the cursor. " + ("It passes through every enemy in its path." if spec.get("pierce", false) else "It stops at the first enemy it hits.")
			facts.append("Damage  %d" % roundi(spec["dmg"] * hero.power))
			facts.append("Range  %d" % spec["range"])
		"slam":
			what = "Hits every enemy around you."
			facts.append("Damage  %d" % roundi(spec["dmg"] * hero.power))
			facts.append("Radius  %.1f" % spec["radius"])
		"dash":
			what = "Leap toward the cursor and hit every enemy where you land."
			facts.append("Damage  %d" % roundi(spec["dmg"] * hero.power))
			facts.append("Range  %d" % spec["range"])
			facts.append("Radius  %.1f" % spec["radius"])
		"heal":
			what = "Heals you and allied heroes around you."
			facts.append("Heal  %d" % roundi(spec["amount"] * hero.power))
			facts.append("Radius  %.1f" % spec["radius"])
		"blast":
			what = "Blasts every enemy around the cursor."
			facts.append("Damage  %d" % roundi(spec["dmg"] * hero.power))
			facts.append("Range  %d" % spec["range"])
			facts.append("Radius  %.1f" % spec["radius"])
		"volley":
			what = "Fires a fan of %d bolts toward the cursor. Each stops at the first enemy it hits." % spec["count"]
			facts.append("Damage  %d each" % roundi(spec["dmg"] * hero.power))
			facts.append("Range  %d" % spec["range"])
		"drain":
			what = "Hits every enemy around you and heals you for %d%% of the damage dealt." % roundi(spec["leech"] * 100.0)
			facts.append("Damage  %d" % roundi(spec["dmg"] * hero.power))
			facts.append("Radius  %.1f" % spec["radius"])
		"buff":
			var gains := PackedStringArray()
			var stats: Dictionary = spec["stats"]
			for key: String in stats:
				match key:
					"speed": gains.append("+%.1f move speed" % stats[key])
					"haste": gains.append("+%d%% attack speed" % roundi(stats[key] * 100.0))
					"power": gains.append("+%d%% ability power" % roundi(stats[key] * 100.0))
					"armor": gains.append("%d%% less damage taken" % roundi(stats[key] * 100.0))
			what = "%s for %d seconds: %s." % ["You and allied heroes around you gain" if spec.has("radius") else "You gain",
				spec["time"], ", ".join(gains)]
			if spec.has("radius"):
				facts.append("Radius  %.1f" % spec["radius"])
			scaled = false
		_:
			what = "Teleport toward the cursor."
			facts.append("Range  %d" % spec["range"])
			scaled = false
	var short: bool = hero.mana < spec["mana"]
	var text := "[font_size=18][color=#ffd640]%s[/color][/font_size]   [color=#9aa0ad][%s][/color]\n%s\n" % [
		spec["name"], Tune.SLOTS[slot].to_upper(), what]
	if hero.level < spec.get("level", 1):
		text += "[color=#ff7060]Unlocks at level %d.[/color]\n" % spec["level"]
	text += "[color=#c8d0e0]%s[/color]\n" % "     ".join(facts)
	text += "[color=#c8d0e0]Cooldown  %.1f s[/color]     [color=%s]Mana  %d%s[/color]" % [
		hero.cooldown(slot), "#ff7060" if short else "#6fb0ff", spec["mana"], "  (not enough)" if short else ""]
	if scaled:
		text += "\n[color=#ff9a50]Yelling as it lands multiplies it, up to x%.0f.[/color]" % Tune.YELL_MULT_MAX
	return text


# --- Scoreboard ----------------------------------------------------------------------

## Centre of the screen while Tab is held, and once the match is over.
func _build_board(root: Control) -> void:
	_board = _panel()
	_board.visible = false
	_board.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_board)
	_board.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_board.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_board.grow_vertical = Control.GROW_DIRECTION_BOTH
	_board.position.y -= 44.0  # sit above the hero panel
	_board_text = RichTextLabel.new()
	_board_text.bbcode_enabled = true
	_board_text.fit_content = true
	_board_text.scroll_active = false
	_board_text.autowrap_mode = TextServer.AUTOWRAP_OFF
	_board_text.custom_minimum_size = Vector2(620, 0)
	_board_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_board.add_child(_board_text)


## Every hero's level, score, gold and items, grouped by team.
func _refresh_board() -> void:
	var me: Hero = match_node.my_hero()
	var cell := "[cell padding=6,1,16,1][color=%s]%s[/color][/cell]"
	var text := ""
	if match_node.over:
		text = "[center][font_size=34]%s[/font_size][/center]\n" % ("VICTORY" if match_node.winner == Net.my_team() else "DEFEAT")
	text += "[table=8]"
	for team in 2:
		var rows := ""
		var kills := 0
		for u in match_node.units.get_children():
			if not (u is Hero) or u.team != team:
				continue
			kills += u.kills
			var who := str(Net.players.get(u.peer_id, {}).get("name", "Player")).replace("[", "[lb]")
			if u.dead:
				who += "  (%d s)" % ceili(u.respawn_left)
			var held := PackedStringArray()
			for index: int in u.items:
				held.append(_initials(Tune.ITEMS[index]["name"]))
			var shade := "#ffe080" if u == me else ("#8a8f99" if u.dead else "#ffffff")
			var purse := str(u.gold) if u.team == Net.my_team() else "-"  # enemy gold stays secret
			for value in [who, u.def["name"], u.level, u.kills, u.deaths, u.cs, purse, " ".join(held)]:
				rows += cell % [shade, value]
		# Team heading, then the column titles, then one row per hero.
		var tint := "#" + Tune.team_color(team).lightened(0.25).to_html(false)
		text += "[cell padding=6,%d,16,1][font_size=20][color=%s]%s  -  %d kills[/color][/font_size][/cell]" % [
			0 if team == 0 else 14, tint, Tune.team_name(team), kills]
		for i in 7:
			text += "[cell][/cell]"
		for title in ["Player", "Hero", "Lv", "K", "D", "CS", "Gold", "Items"]:
			text += cell % ["#9aa0ad", title]
		text += rows
	text += "[/table]"
	if match_node.over:
		text += "\n[center][color=#9aa0ad]Back to the lobby in %d[/color][/center]" % ceili(match_node.over_left)
	if _board_text.text != text:
		_board_text.text = text
