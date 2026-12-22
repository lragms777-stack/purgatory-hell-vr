extends Node3D
const S := 0.6
const PORT := 7777
const SPOT := {"spawn": Vector3(0, 2, 0), "lobby": Vector3(-1000, 1, 0), "hospital": Vector3(1000, 1, 6)}
const BUTTON := Vector3(0, 2.3, -81) * S
var body := CharacterBody3D.new()
var origin := XROrigin3D.new()
var cam := XRCamera3D.new()
var hands: Array = []
var last := [Vector3.ZERO, Vector3.ZERO]
var label := Label3D.new()
var area := "spawn"
var monster := -1          # -1 = normal player, 0 or 1 = which monster
var others := {}           # id -> visuals
var info := {}             # id -> [head, left, right, area, monster]
var npc: Node3D
var timer := 30.0
var round_left := 0.0
var vr := false
var udp := PacketPeerUDP.new()

func _ready():
	var xr = XRServer.find_interface("OpenXR")
	vr = xr != null and xr.is_initialized()
	if vr: get_viewport().use_xr = true
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.05, 0, 0)
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.6, 0.45, 0.45)
	add_child(env)
	_map("regular", Vector3.ZERO); _map("lobby", SPOT.lobby * Vector3(1, 0, 1)); _map("hospital", Vector3(1000, 0, 0))
	var col := CollisionShape3D.new()
	col.shape = SphereShape3D.new(); col.shape.radius = 0.3
	col.position.y = 0.3
	body.add_child(col); body.add_child(origin); origin.add_child(cam)
	for n in ["left_hand", "right_hand"]:
		var c := XRController3D.new(); c.tracker = n
		c.add_child(_ball(0.07, Color(0.4, 0.6, 0.9)))
		origin.add_child(c); hands.append(c)
	label.pixel_size = 0.001; label.position = Vector3(0, -0.15, -0.8); label.no_depth_test = true
	cam.add_child(label)
	if not vr: cam.position.y = 1.4
	add_child(body); body.position = SPOT.spawn
	var b := _ball(0.35, Color.RED); b.position = BUTTON; add_child(b)
	npc = _model("mbra", 2.6); add_child(npc); npc.position = Vector3(25, 0, 25)
	_connect_lan()

func _map(n: String, at: Vector3):
	var m: Node3D = load("res://%s.glb" % n).instantiate()
	m.scale = Vector3.ONE * S; m.position = at; add_child(m)
	for mi in m.find_children("*", "MeshInstance3D", true, false):
		var nm := String(mi.name)
		if not (nm.begins_with("Fire") or nm.begins_with("SafeZone") or nm.begins_with("Papers") or nm.begins_with("Lights")):
			mi.create_trimesh_collision()

func _ball(r: float, c: Color) -> MeshInstance3D:
	var m := MeshInstance3D.new(); m.mesh = SphereMesh.new()
	m.mesh.radius = r; m.mesh.height = r * 2
	var mat := StandardMaterial3D.new(); mat.albedo_color = c
	m.material_override = mat
	return m

func _model(n: String, height: float) -> Node3D:
	var root := Node3D.new()
	var m: Node3D = load("res://%s.glb" % n).instantiate()
	root.add_child(m)
	var box := AABB()
	for mi in m.find_children("*", "MeshInstance3D", true, false):
		box = mi.get_aabb() if box.size == Vector3.ZERO else box.merge(mi.get_aabb())
	var k := height / maxf(box.size.y, 0.01)
	m.scale = Vector3.ONE * k; m.position.y = -box.position.y * k
	return root

# --- LAN: join a game if one is announcing itself, otherwise host ---
func _connect_lan():
	var peer := ENetMultiplayerPeer.new()
	udp.bind(PORT + 1)
	label.text = "Looking for a game..."
	await get_tree().create_timer(2.5).timeout
	if udp.get_available_packet_count() > 0:
		udp.get_packet()
		peer.create_client(udp.get_packet_ip(), PORT)
		udp.close()
	else:
		peer.create_server(PORT, 10)
		udp.close(); udp = PacketPeerUDP.new()
		udp.set_broadcast_enabled(true); udp.set_dest_address("255.255.255.255", PORT + 1)
	multiplayer.multiplayer_peer = peer
	multiplayer.peer_disconnected.connect(func(id):
		info.erase(id)
		if others.has(id): others[id].queue_free(); others.erase(id))

# --- gorilla movement: push off anything your hands touch ---
func _physics_process(dt):
	var move := Vector3.ZERO
	var touching := 0
	if vr:
		for i in 2:
			var now: Vector3 = hands[i].global_position
			var q := PhysicsRayQueryParameters3D.create(cam.global_position, now, 1, [body.get_rid()])
			if get_world_3d().direct_space_state.intersect_ray(q):
				move -= now - last[i]; touching += 1
			last[i] = now
	else:
		var v := Input.get_vector("ui_left", "ui_right", "ui_up", "ui_down")
		body.velocity.x = v.x * 5; body.velocity.z = v.y * 5
	if touching > 0:
		body.velocity = (move / touching / dt).limit_length(8.0)
	else:
		body.velocity.y -= 9.8 * dt
	body.move_and_slide()
	for i in 2:
		last[i] = hands[i].global_position
	if body.position.y < -15: go(area, monster)
	if area == "spawn" and (cam.global_position.distance_to(BUTTON) < 1.2 or hands.any(func(h): return vr and h.global_position.distance_to(BUTTON) < 0.5)):
		go("lobby", -1)

@rpc("authority", "call_local", "reliable")
func go(where: String, as_monster: int):
	area = where; monster = as_monster
	body.position = SPOT[where] + Vector3(randf_range(-2, 2), 0, randf_range(-2, 2))
	if where == "hospital" and as_monster >= 0: body.position = Vector3(1000, 1, -40)
	body.velocity = Vector3.ZERO

@rpc("any_peer", "call_remote", "unreliable")
func sync(data: Array):
	info[multiplayer.get_remote_sender_id()] = data

@rpc("authority", "call_local", "unreliable")
func world(npc_pos: Vector3, text: String):
	if npc.position.distance_to(npc_pos) > 0.01:
		npc.look_at(Vector3(npc_pos.x, npc.position.y, npc_pos.z), Vector3.UP, true)
	npc.position = npc_pos
	label.text = ("YOU ARE THE MONSTER\n" if monster >= 0 else "") + (text if area != "spawn" else "")

func _process(dt):
	_walk()
	var peer = multiplayer.multiplayer_peer
	if not peer is ENetMultiplayerPeer or peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED: return
	var me := [cam.global_position, hands[0].global_position, hands[1].global_position, area, monster]
	sync.rpc(me)
	for id in info: _show(id, info[id])
	if multiplayer.is_server():
		info[1] = me
		_server(dt)

func _show(id: int, d: Array):
	if id == multiplayer.get_unique_id(): return
	if others.has(id) and others[id].get_meta("m") != d[4]:
		others[id].queue_free(); others.erase(id)
	if not others.has(id):
		var n := _model("ghost" if d[4] < 0 else "monster%d" % d[4], 1.6 if d[4] < 0 else 2.6)
		n.set_meta("m", d[4]); add_child(n); others[id] = n
	others[id].position = d[0] - Vector3(0, 1.4, 0)

func _server(dt):
	if Engine.get_process_frames() % 60 == 0 and udp.is_socket_connected() == false:
		udp.put_packet("btm".to_utf8_buffer())
	var waiting := info.keys().filter(func(i): return info[i][3] == "lobby")
	var playing := info.keys().filter(func(i): return info[i][3] == "hospital")
	var text := ""
	if round_left > 0:
		round_left -= dt
		text = "Survive: %d" % round_left
		var bosses := playing.filter(func(i): return info[i][4] >= 0)
		for m in bosses:
			for p in playing:
				if info[p][4] < 0 and info[p][0].distance_to(info[m][0]) < 1.3: go.rpc_id(p, "spawn", -1)
		if round_left <= 0 or (round_left < 115 and (bosses.is_empty() or playing.size() == bosses.size())):
			round_left = 0
			for p in playing: go.rpc_id(p, "spawn", -1)
	elif waiting.size() >= 2:
		timer -= dt
		text = "Starting in %d" % ceil(timer)
		if timer <= 0:
			var boss = waiting.pick_random()
			var kind := randi() % 2
			for p in waiting: go.rpc_id(p, "hospital", kind if p == boss else -1)
			round_left = 120; timer = 30
	else:
		timer = 30
		text = "Need 2 or more players (%d/2)" % waiting.size()
	# normal Mbra hunts anyone outside the safe zone
	var target = null
	for i in info:
		var h: Vector3 = info[i][0]
		if info[i][3] == "spawn" and Vector2(h.x, h.z).length() > 30 * S:
			if target == null or npc.position.distance_to(h) < npc.position.distance_to(info[target][0]): target = i
	var goal := Vector3(25, 0, 25).rotated(Vector3.UP, Time.get_ticks_msec() * 0.0001)
	if target != null:
		goal = info[target][0] * Vector3(1, 0, 1)
		if npc.position.distance_to(goal) < 1.2: go.rpc_id(target, "spawn", -1)
	var next := npc.position.move_toward(goal, (3.5 if target != null else 1.5) * dt)
	if Vector2(next.x, next.z).length() < 31 * S: next = next.normalized() * 31 * S
	world.rpc(next, text)

# --- custom walk animation for the Mbra with legs ---
func _walk():
	var found := npc.find_children("*", "Skeleton3D", true, false)
	if found.is_empty(): return
	var sk: Skeleton3D = found[0]
	var t := Time.get_ticks_msec() * 0.006
	for side in [["L", 0.0], ["R", PI]]:
		var s := sin(t + side[1])
		for part in [["UpperLeg_", s * 0.6], ["LowerLeg_", max(0.0, -s) * 0.8], ["UpperArm_", -s * 0.4]]:
			var b := sk.find_bone(part[0] + side[0])
			if b >= 0:
				sk.set_bone_pose_rotation(b, sk.get_bone_rest(b).basis.get_rotation_quaternion() * Quaternion(Vector3.RIGHT, part[1]))
