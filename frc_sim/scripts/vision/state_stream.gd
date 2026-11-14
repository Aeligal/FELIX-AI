## Sends a running match to another window / machine (one JSON line per frame) and applies it to a dummy GameCore there,
## so the 3D view can be shown twice (the windows laptop plays and renders the cameras, the Mac shows the same match).
extends RefCounted

const Fuel = preload("res://scripts/fuel.gd")

var server: TCPServer = null
var peers: Array = []
var client: StreamPeerTCP = null
var _buf := ""


func listen(port: int) -> bool:
	server = TCPServer.new()
	return server.listen(port) == OK


## Call once per frame on the sender: accepts viewers and sends them the state of `core`.
func broadcast(core) -> void:
	while server != null and server.is_connection_available():
		peers.append(server.take_connection())
	if peers.is_empty():
		return
	var rb: Array = []
	for r in core.robots:
		rb.append([snappedf(r.pos.x, 0.001), snappedf(r.pos.y, 0.001), snappedf(r.heading, 0.001)])
	var fu = core.fuel
	var fl: Array = []
	for i in fu.n:
		var st: int = fu.state[i]
		if st == Fuel.FLOOR:
			fl.append([st, snappedf(fu.pos[i].x, 0.01), snappedf(fu.pos[i].y, 0.01), 0.0])
		elif st == Fuel.AIR:
			fl.append([st, snappedf(fu.pos[i].x, 0.01), snappedf(fu.pos[i].y, 0.01), snappedf(fu.z[i], 0.01)])
		else:
			fl.append([st, 0.0, 0.0, 0.0])
	var line := JSON.stringify({"t": core.t, "fi": core.first_inactive, "sb": core.score.blue.total, "sr": core.score.red.total, "r": rb, "f": fl}) + "\n"
	var data := line.to_utf8_buffer()
	var keep: Array = []
	for p in peers:
		p.poll()
		if p.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			p.put_data(data)
			keep.append(p)
	peers = keep


func connect_to(host: String, port: int) -> bool:
	client = StreamPeerTCP.new()
	return client.connect_to_host(host, port) == OK


## Viewer side: applies the newest state to `core`. Returns true if one arrived.
func receive(core) -> bool:
	if client == null:
		return false
	client.poll()
	if client.get_status() == StreamPeerTCP.STATUS_ERROR or client.get_status() == StreamPeerTCP.STATUS_NONE:
		return false
	var n := client.get_available_bytes()
	if n > 0:
		_buf += client.get_utf8_string(n)
	var last := ""
	while true:
		var k := _buf.find("\n")
		if k < 0:
			break
		last = _buf.substr(0, k)
		_buf = _buf.substr(k + 1)
	if last == "":
		return false
	var d = JSON.parse_string(last)
	if not (d is Dictionary):
		return false
	core.t = d.t
	core.first_inactive = d.fi
	core.score.blue.total = d.sb
	core.score.red.total = d.sr
	for i in core.robots.size():
		core.robots[i].pos = Vector2(d.r[i][0], d.r[i][1])
		core.robots[i].heading = d.r[i][2]
	var fu = core.fuel
	for i in mini(fu.n, d.f.size()):
		fu.state[i] = int(d.f[i][0])
		fu.pos[i] = Vector2(d.f[i][1], d.f[i][2])
		fu.z[i] = d.f[i][3]
	return true
