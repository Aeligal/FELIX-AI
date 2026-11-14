## Talks to the Python camera brain (vision/camnet/brain.py): sends the six rendered frames, gets Limelight-style results back.
## Asynchronous: send_frames() returns at once, poll() returns a reply when one has arrived (like reading a NetworkTable).
extends RefCounted

const Spec = preload("res://scripts/vision/camera_spec.gd")

var peer := StreamPeerTCP.new()
var buf := PackedByteArray()
var busy := false                  # a request is out
var seq := 0
var sent := {}                     # seq -> {t_us, cams}
var stats := {"rtt_ms": 0.0, "infer_ms": 0.0, "brain_ms": 0.0, "readback_ms": 0.0, "fps": 0.0}
var _replies := 0
var _fps_t := 0.0


func connect_to(host: String, port: int, tags: Array, timeout_s := 8.0) -> bool:
	peer.big_endian = true
	if peer.connect_to_host(host, port) != OK:
		return false
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < timeout_s * 1000.0:
		peer.poll()
		if peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			break
		OS.delay_msec(20)
	if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		return false
	peer.set_no_delay(true)
	var head := JSON.stringify({"hello": true, "tags": tags.map(func(t): return {"id": t.id, "corners": t.corners.map(func(c): return [c.x, c.y, c.z])})}).to_utf8_buffer()
	peer.put_u32(head.size())
	peer.put_data(head)
	var t1 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t1 < 5000:
		var r = poll()
		if r != null:
			return true
		OS.delay_msec(10)
	return false


func send_frames(images: Array, cams: Array, t: float) -> void:
	seq += 1
	var robots: Array = []
	var raw := PackedByteArray()
	for k in images.size():
		var im: Image = images[k]
		if im.get_format() != Image.FORMAT_RGB8:
			im.convert(Image.FORMAT_RGB8)
		raw.append_array(im.get_data())
		robots.append({"robot": cams[k].robot, "cam": cams[k].cam})
	var head := JSON.stringify({"cams": robots, "t": t, "seq": seq}).to_utf8_buffer()
	peer.put_u32(head.size())
	peer.put_data(head)
	peer.put_data(raw)
	sent[seq] = {"t_us": Time.get_ticks_usec(), "cams": cams}
	busy = true


## A reply {results, seq, t, infer_ms, ms, cams: the poses the frames were taken from} or null.
func poll():
	peer.poll()
	var n := peer.get_available_bytes()
	if n > 0:
		var r := peer.get_data(n)
		if r[0] == OK:
			buf.append_array(r[1])
	var nl := buf.find(10)
	if nl < 0:
		return null
	var line := buf.slice(0, nl).get_string_from_utf8()
	buf = buf.slice(nl + 1)
	var d = JSON.parse_string(line)
	if not (d is Dictionary):
		return null
	busy = false
	if d.has("seq") and sent.has(int(d.seq)):
		var s: Dictionary = sent[int(d.seq)]
		d["cams"] = s.cams
		stats.rtt_ms = lerpf(stats.rtt_ms, (Time.get_ticks_usec() - s.t_us) / 1000.0, 0.2)
		stats.infer_ms = lerpf(stats.infer_ms, d.get("infer_ms", 0.0), 0.2)
		stats.brain_ms = lerpf(stats.brain_ms, d.get("ms", 0.0), 0.2)
		sent.erase(int(d.seq))
		_replies += 1
	return d
