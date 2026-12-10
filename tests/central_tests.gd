## The Hi-Fi on a RetroXR with global connectors, in the real game: it works through the game's own Subsonic connection
## (canned here), holds no salt or token, and its menu asks for no sign-in. Needs no network and no server.
extends Node

const Api = preload("res://mods/xargon.subsonic/scripts/sb_api.gd")
const Central = preload("res://mods/xargon.subsonic/scripts/sb_central.gd")
const Config = preload("res://mods/xargon.subsonic/scripts/sb_config.gd")
const Pages = preload("res://mods/xargon.subsonic/scripts/sb_pages.gd")
const SCRATCH := "user://sb_central"
const EXPECTED_CASES := 22

var _cases := 0
var _failed := 0


## The game's connection, canned: an album list, a refusal on demand, and files that are written where asked.
class FakeMs extends RefCounted:
	var configured := true
	var calls: Array = []
	var answer: Dictionary = {}

	func is_configured(_kind: String) -> bool:
		return configured

	func server_url(_kind: String) -> String:
		return "http://game.example:4533" if configured else ""

	func account(_kind: String) -> Dictionary:
		return {"user": "alice"} if configured else {}

	func request(_kind: String, _host: Node, endpoint: String, _method: int = 0, body: Variant = null) -> Dictionary:
		calls.append([endpoint, body])
		if not answer.is_empty():
			return answer
		return {"ok": true, "code": 200, "error": "", "data": {"status": "ok", "albumList2": {"album": [
			{"id": "a1", "name": "One", "artist": "X", "songCount": 3}]}}}

	func download(_kind: String, _host: Node, endpoint: String, to_path: String, params: Dictionary = {}) -> Dictionary:
		calls.append(["download " + endpoint, params])
		var f := FileAccess.open(to_path, FileAccess.WRITE)
		f.store_buffer(PackedByteArray([1, 2, 3, 4]))
		f.close()
		return {"ok": true, "code": 200, "error": ""}

	func open_url(_kind: String, endpoint: String, params: Dictionary = {}) -> String:
		return "http://game.example:4533/rest/%s.view?id=%s&t=FROM-THE-GAME" % [endpoint, str(params.get("id", ""))]


func _check(ok: bool, what: String) -> void:
	_cases += 1
	if not ok:
		_failed += 1
		print("[sb-central] FAIL ", what)


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _ready() -> void:
	_run.call_deferred()


func _unit() -> SubsonicHifi:
	var h := (load("res://mods/xargon.subsonic/scenes/subsonic_hifi.tscn") as PackedScene).instantiate() as SubsonicHifi
	add_child(h)
	await _frames(3)
	return h


## One call, its answer: [ok, data, code].
func _ask(h: SubsonicHifi, call: Array) -> Array:
	var box := {}
	h.client.call_api(call, func(ok: bool, data: Variant, code: int) -> void: box["r"] = [ok, data, code])
	var t := 0.0
	while not box.has("r") and t < 5.0:
		await get_tree().process_frame
		t += get_process_delta_time()
	return box.get("r", [false, "no answer", -1])


func _run() -> void:
	OS.set_environment("XENU_SB_SETTINGS", SCRATCH + "/settings.json")
	OS.set_environment("XENU_SB_CACHE", SCRATCH + "/cache")
	DirAccess.make_dir_recursive_absolute(SCRATCH + "/cache")
	DirAccess.remove_absolute(SCRATCH + "/settings.json")
	var ms := FakeMs.new()
	Central.ms = ms
	var h := await _unit()
	# Signed in by the game's account, with nothing of its own.
	_check(h.is_signed_in() and h.status == "", "central: signed in by the game's connection, with no sign-in of its own")
	_check(h.client.base == "http://game.example:4533" and h.client.user == "alice", "central: the game's server and account")
	_check(h.client.token == "" and h.client.salt == "", "central: no salt or token held here")
	var r := await _ask(h, Api.get_album_list("newest"))
	_check(r[0] and Api.album_list(r[1]).size() == 1, "central: a call goes through the game and is read as ever")
	var sent: Array = ms.calls.back()
	_check(sent[0] == "getAlbumList2" and sent[1] is Dictionary and sent[1]["type"] == "newest", "central: the endpoint and its parameters reach the game's connection")
	_check(h.client.url_for(Api.stream("s1")) == "http://game.example:4533/rest/stream.view?id=s1&t=FROM-THE-GAME", "central: the stream is opened at the address the game gives")
	# The old sign-in does nothing and writes nothing.
	h.set_server("http://other.example:4533")
	var done := {}
	h.sign_in("bob", "pw", func(ok: bool, msg: String) -> void: done["r"] = [ok, msg])
	_check(done.has("r") and "Connectors" in str(done["r"][1]), "central: the old sign-in says where to sign in")
	var written := FileAccess.get_file_as_string(SCRATCH + "/settings.json")
	_check(not written.contains("other.example") and not written.contains("\"token\"") and not written.contains("FROM-THE-GAME"), "central: and keeps no address or token of its own")
	h.sign_out()
	_check(h.is_signed_in(), "central: signing out here changes nothing")
	# Files: a cover and a song.
	var bytes := {}
	h.client.fetch_bytes(Api.cover_art("c1", 64), func(ok: bool, data: Variant, _c: int) -> void: bytes["r"] = [ok, data])
	await _frames(3)
	_check(bytes.has("r") and bytes["r"][0] and (bytes["r"][1] as PackedByteArray).size() == 4, "central: a cover comes back as bytes")
	var dest := SCRATCH + "/cache/song.part"
	var got := {}
	h.client.download(Api.stream("s1"), dest, func(ok: bool, _d: Variant, _c: int) -> void: got["ok"] = ok)
	await _frames(3)
	_check(got.get("ok", false) and FileAccess.file_exists(dest), "central: a song is saved where asked")
	# Refusals: Subsonic's own (error 40) and the HTTP kind.
	var refused := {"n": 0}
	h.client.auth_failed.connect(func() -> void: refused["n"] += 1)
	ms.answer = {"ok": false, "code": 40, "error": "Wrong", "data": {"status": "failed", "error": {"code": 40, "message": "Wrong"}}}
	r = await _ask(h, Api.get_artists())
	_check(not r[0] and r[2] == 40 and refused["n"] == 1, "central: the game's sign-in refused (error 40) is reported")
	ms.answer = {"ok": false, "code": 401, "error": "HTTP 401", "data": null}
	r = await _ask(h, Api.get_artists())
	_check(not r[0] and r[2] == 401 and refused["n"] == 2, "central: and so is an HTTP 401")
	ms.answer = {"ok": false, "code": 0, "error": "no answer", "data": null}
	r = await _ask(h, Api.get_artists())
	_check(not r[0] and r[2] == 0 and refused["n"] == 2 and not h.client.reachable, "central: no answer marks the server unreachable, not refused")
	ms.answer = {}
	# Not set up in the game: not signed in, and the page says where to set it up.
	ms.configured = false
	_check(not h.is_signed_in(), "central: Subsonic not set up in the game: the unit is not signed in")
	r = await _ask(h, Api.get_artists())
	_check(not r[0] and str(r[1]) == "not signed in", "central: and a call says so without asking the game")
	var ui := (load("res://mods/xargon.subsonic/scenes/hifi_options_2d.tscn") as PackedScene).instantiate()
	add_child(ui)
	await _frames(2)
	var state := {"status": "x", "ok": false, "server": "", "user": "", "signed_in": false, "central": true, "stations": [],
		"cache_mb": 100, "cache_used": 0, "quality": 0, "ignore_gravity": false}
	ui.populate(state)
	_check(not (ui.get("_server_edit") as LineEdit).get_parent().visible and not (ui.get("_sign_in_btn") as Button).visible, "central: the menu shows no server field and no sign-in")
	_check((ui.get("_central_note") as Label).visible and "OPTIONS > Connectors" in (ui.get("_central_note") as Label).text, "central: but says where to set it up")
	state["central"] = false
	ui.populate(state)
	_check((ui.get("_server_edit") as LineEdit).get_parent().visible and (ui.get("_sign_in_btn") as Button).visible and not (ui.get("_central_note") as Label).visible, "an older RetroXR: the menu keeps its own sign-in")
	ms.configured = true
	Central.ms = null
	h.queue_free()
	var older := await _unit()
	_check(not older.is_signed_in(), "an older RetroXR: the unit has only its own sign-in (none saved here)")
	_check(older.client.base == "", "and no server of the game's")
	older.set_server("http://own.example:4533")
	_check(older.client.base == "http://own.example:4533", "and the address it is given is its own")
	print("[sb-central] %d cases, %d failed" % [_cases, _failed])
	if _cases != EXPECTED_CASES:
		print("[sb-central] FAIL expected %d cases, ran %d" % [EXPECTED_CASES, _cases])
		get_tree().quit(1)
		return
	get_tree().quit(1 if _failed > 0 else 0)
