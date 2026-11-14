#include "protocol.h"

#include <cmath>

#include "json.h"

namespace proto {

namespace {

// Parses a reply line and turns a server {"error": "..."} into an error message.
std::string parseReply(const std::string& line, json::Value& v) {
  std::string err;
  if (!json::parse(line, v, err)) return "bad reply from server (" + err + "): " + line.substr(0, 200);
  if (!v.isObject()) return "bad reply from server (not a JSON object): " + line.substr(0, 200);
  if (const json::Value* e = v.get("error"))
    return "server error: " + (e->isString() ? e->text : std::string("(no message)"));
  return "";
}

// Reads a JSON array of numbers into floats.
std::string readFloats(const json::Value* v, const char* name, std::vector<float>& out) {
  if (!v || !v->isArray()) return std::string("missing or invalid \"") + name + "\" array";
  out.clear();
  for (const json::Value& x : v->items) {
    if (!x.isNumber()) return std::string("\"") + name + "\" must contain only numbers";
    out.push_back(static_cast<float>(x.number));
  }
  return "";
}

std::string readInt(const json::Value& obj, const char* name, int& out) {
  const json::Value* v = obj.get(name);
  if (!v || !v->isNumber()) return std::string("missing number \"") + name + "\"";
  out = static_cast<int>(v->number);
  return "";
}

// Optional whole number: missing is fine (out unchanged), anything else must be a number.
std::string readOptionalInt(const json::Value& obj, const char* name, int& out) {
  const json::Value* v = obj.get(name);
  if (!v) return "";
  if (!v->isNumber()) return std::string("\"") + name + "\" must be a number";
  out = static_cast<int>(v->number);
  return "";
}

std::string readOptionalLevel(const json::Value& obj, LevelInfo& out) {
  std::string err = readOptionalInt(obj, "level", out.level);
  if (!err.empty()) return err;
  const json::Value* n = obj.get("name");
  if (n && n->isString()) out.name = n->text;
  if (const json::Value* r = obj.get("route_length")) {
    if (!r->isNumber()) return "\"route_length\" must be a number";
    out.routeLength = r->number;
  }
  if (const json::Value* m = obj.get("maze_seed")) {
    if (!m->isNumber()) return "\"maze_seed\" must be a number";
    out.mazeSeed = static_cast<long long>(m->number);
  }
  if (const json::Value* f = obj.get("family"))
    if (f->isString()) out.family = f->text;
  if (const json::Value* st = obj.get("set"))
    if (st->isString()) out.set = st->text;
  err = readOptionalInt(obj, "moving_walls", out.movingWalls);
  if (!err.empty()) return err;
  return readOptionalInt(obj, "difficulty", out.difficulty);
}

std::string readBool(const json::Value& obj, const char* name, bool& out) {
  const json::Value* v = obj.get(name);
  if (!v || !v->isBool()) return std::string("missing true/false \"") + name + "\"";
  out = v->boolean;
  return "";
}

}  // namespace

// ---------------------------------------------------------------- client side

std::string encodeHello(int obsVersion, const std::string& guide, const std::string& timeLimit,
                        const std::string& extraFields) {
  std::string f;
  if (obsVersion > 0) f += ",\"obs_version\":" + std::to_string(obsVersion);
  if (!guide.empty()) f += ",\"guide\":" + json::quote(guide);
  if (!timeLimit.empty()) f += ",\"time_limit\":" + json::quote(timeLimit);
  return "{\"cmd\":\"hello\"" + f + extraFields + "}";
}
std::string encodeClose() { return "{\"cmd\":\"close\"}"; }
std::string encodeSetLevel(int level, const std::string& set) {
  std::string extra = set.empty() ? "" : ",\"set\":" + json::quote(set);
  return "{\"cmd\":\"set_level\",\"level\":" + std::to_string(level) + extra + "}";
}
std::string encodeReset(unsigned seed, const MazeRequest& maze, double startNearGoal, bool startDodge) {
  std::string m;
  if (maze.difficulty > 0)
    m = ",\"maze\":{\"seed\":" + std::to_string(maze.seed) + ",\"difficulty\":" + std::to_string(maze.difficulty) +
        (maze.family.empty() ? "" : ",\"family\":" + json::quote(maze.family)) + "}";
  if (startNearGoal > 0) {
    char b[48];
    std::snprintf(b, sizeof b, ",\"start_near_goal\":%.3f", startNearGoal);
    m += b;
  }
  if (startDodge) m += ",\"start_dodge\":true";
  return "{\"cmd\":\"reset\",\"seed\":" + std::to_string(seed) + m + "}";
}
std::string encodeSetMaze(int difficulty, long long seed) {
  std::string f;
  if (difficulty > 0) f += ",\"difficulty\":" + std::to_string(difficulty);
  if (seed >= 0) f += ",\"seed\":" + std::to_string(seed);
  return "{\"cmd\":\"set_maze\"" + f + "}";
}
std::string encodeStep(const std::vector<float>& action) {
  return "{\"cmd\":\"step\",\"action\":" + json::floatArray(action) + "}";
}

std::string decodeHello(const std::string& line, HelloInfo& out) {
  json::Value v;
  std::string err = parseReply(line, v);
  if (!err.empty()) return err;
  const json::Value* ok = v.get("ok");
  if (!ok || !ok->isBool() || !ok->boolean) return "hello reply without \"ok\":true";
  for (auto e : {readInt(v, "protocol", out.protocol), readInt(v, "obs_size", out.obsSize),
                 readInt(v, "action_size", out.actionSize), readInt(v, "control_hz", out.controlHz),
                 readOptionalInt(v, "levels", out.levels), readOptionalInt(v, "level", out.level),
                 readOptionalInt(v, "difficulties", out.difficulties),
                 readOptionalInt(v, "moving_difficulties", out.movingDifficulties),
                 readOptionalInt(v, "moving_levels", out.movingLevels), readOptionalInt(v, "obs_version", out.obsVersion)})
    if (!e.empty()) return "hello reply: " + e;
  if (const json::Value* g = v.get("guide"); g && g->isString()) out.guide = g->text;
  if (const json::Value* t = v.get("time_limit"); t && t->isString()) out.timeLimit = t->text;
  if (const json::Value* g = v.get("goal"); g && g->isString()) out.goalRule = g->text;
  if (const json::Value* p = v.get("gps_plain"); p && p->isBool()) out.gpsPlain = p->boolean ? 1 : 0;
  if (const json::Value* m = v.get("gps_moving"); m && m->isBool()) out.gpsMoving = m->boolean ? 1 : 0;
  if (v.get("mirror_perm")) {
    std::vector<float> perm;
    for (auto e : {readFloats(v.get("mirror_perm"), "mirror_perm", perm),
                   readFloats(v.get("mirror_sign"), "mirror_sign", out.mirrorSign),
                   readFloats(v.get("mirror_action_sign"), "mirror_action_sign", out.mirrorActionSign)})
      if (!e.empty()) return "hello reply: " + e;
    out.mirrorPerm.assign(perm.begin(), perm.end());
    if (static_cast<int>(perm.size()) != out.obsSize || out.mirrorSign.size() != perm.size() ||
        static_cast<int>(out.mirrorActionSign.size()) != out.actionSize)
      return "hello reply: mirror sizes do not match obs_size / action_size";
    for (int p : out.mirrorPerm)
      if (p < 0 || p >= out.obsSize) return "hello reply: mirror_perm out of range";
  }
  if (out.protocol != kProtocolVersion)
    return "protocol version mismatch: server " + std::to_string(out.protocol) + ", client " +
           std::to_string(kProtocolVersion);
  if (out.obsSize <= 0 || out.actionSize <= 0) return "hello reply: sizes must be positive";
  return "";
}

std::string decodeReset(const std::string& line, std::vector<float>& obs, LevelInfo* level) {
  json::Value v;
  std::string err = parseReply(line, v);
  if (!err.empty()) return err;
  err = readFloats(v.get("obs"), "obs", obs);
  if (err.empty() && level) err = readOptionalLevel(v, *level);
  return err.empty() ? "" : "reset reply: " + err;
}

std::string decodeSetLevel(const std::string& line, LevelInfo& out) {
  json::Value v;
  std::string err = parseReply(line, v);
  if (!err.empty()) return err;
  const json::Value* ok = v.get("ok");
  if (!ok || !ok->isBool() || !ok->boolean) return "set_level reply without \"ok\":true";
  err = readInt(v, "level", out.level);
  if (!err.empty()) return "set_level reply: " + err;
  const json::Value* n = v.get("name");
  out.name = (n && n->isString()) ? n->text : "";
  const json::Value* st = v.get("set");
  out.set = (st && st->isString()) ? st->text : "";
  return "";
}

std::string decodeStep(const std::string& line, rl::StepResult& out) {
  json::Value v;
  std::string err = parseReply(line, v);
  if (!err.empty()) return err;
  err = readFloats(v.get("obs"), "obs", out.obs);
  if (!err.empty()) return "step reply: " + err;
  const json::Value* r = v.get("reward");
  if (!r || !r->isNumber()) return "step reply: missing number \"reward\"";
  out.reward = static_cast<float>(r->number);
  for (auto e : {readBool(v, "done", out.done), readBool(v, "truncated", out.truncated)})
    if (!e.empty()) return "step reply: " + e;
  const json::Value* ev = v.get("event");
  out.event = (ev && ev->isString()) ? ev->text : "none";
  const json::Value* pr = v.get("progress");
  out.progress = (pr && pr->isNumber()) ? static_cast<float>(pr->number) : -1.0f;
  const json::Value* hit = v.get("hit");
  out.hit = (hit && hit->isString()) ? hit->text : "";
  return "";
}

std::string decodeSetMaze(const std::string& line, LevelInfo& out) {
  json::Value v;
  std::string err = parseReply(line, v);
  if (!err.empty()) return err;
  const json::Value* ok = v.get("ok");
  if (!ok || !ok->isBool() || !ok->boolean) return "set_maze reply without \"ok\":true";
  out = LevelInfo();
  if (const json::Value* m = v.get("maze_seed"))
    if (m->isNumber()) out.mazeSeed = static_cast<long long>(m->number);
  err = readOptionalInt(v, "difficulty", out.difficulty);
  if (!err.empty()) return "set_maze reply: " + err;
  const json::Value* n = v.get("name");
  if (n && n->isString()) out.name = n->text;
  return "";
}

// ---------------------------------------------------------------- server side

std::string decodeRequest(const std::string& line, Request& out) {
  json::Value v;
  std::string err;
  if (!json::parse(line, v, err)) return "malformed JSON: " + err;
  const json::Value* cmd = v.get("cmd");
  if (!cmd || !cmd->isString()) return "expected a JSON object with a string field \"cmd\"";
  out = Request();
  out.cmd = cmd->text;
  if (out.cmd == "reset") {
    const json::Value* s = v.get("seed");
    if (s && !s->isNumber()) return "\"seed\" must be a number";
    out.seed = s ? static_cast<unsigned>(s->number) : 0u;
    if (const json::Value* m = v.get("maze")) {
      const json::Value* ms = m->get("seed");
      const json::Value* md = m->get("difficulty");
      if (!ms || !ms->isNumber() || !md || !md->isNumber() || ms->number < 0 || md->number < 1)
        return "\"maze\" must be {\"seed\": number >= 0, \"difficulty\": number >= 1}";
      out.maze.seed = static_cast<long long>(ms->number);
      out.maze.difficulty = static_cast<int>(md->number);
      if (const json::Value* mf = m->get("family"))
        if (mf->isString()) out.maze.family = mf->text;
    }
  } else if (out.cmd == "step") {
    err = readFloats(v.get("action"), "action", out.action);
    if (!err.empty()) return err;
  } else if (out.cmd == "set_level") {
    const json::Value* l = v.get("level");
    if (!l || !l->isNumber() || l->number < -1e9 || l->number > 1e9 ||
        l->number != static_cast<double>(static_cast<int>(l->number)))
      return "\"level\" must be a whole number (1-based)";
    out.level = static_cast<int>(l->number);
  } else if (out.cmd == "set_maze") {
    out.maze.seed = -1;  // -1 / 0 = not given: keep the current value
    for (const char* key : {"difficulty", "seed"}) {
      const json::Value* f = v.get(key);
      if (f && (!f->isNumber() || f->number < 0 || f->number > 2e9 ||
                f->number != static_cast<double>(static_cast<long long>(f->number))))
        return std::string("\"") + key + "\" must be a whole number";
    }
    if (const json::Value* d = v.get("difficulty")) out.maze.difficulty = static_cast<int>(d->number);
    if (const json::Value* sd = v.get("seed")) out.maze.seed = static_cast<long long>(sd->number);
  } else if (out.cmd != "hello" && out.cmd != "close") {
    return "unknown cmd '" + out.cmd + "'";
  }
  return "";
}

std::string encodeHelloReply(const HelloInfo& i) {
  std::string levels;
  if (i.levels > 0) levels = ",\"levels\":" + std::to_string(i.levels) + ",\"level\":" + std::to_string(i.level);
  if (i.difficulties > 0) levels += ",\"difficulties\":" + std::to_string(i.difficulties);
  return "{\"ok\":true,\"protocol\":" + std::to_string(i.protocol) + ",\"obs_size\":" +
         std::to_string(i.obsSize) + ",\"action_size\":" + std::to_string(i.actionSize) +
         ",\"control_hz\":" + std::to_string(i.controlHz) + levels + "}";
}

std::string encodeResetReply(const std::vector<float>& obs, const LevelInfo& level) {
  std::string extra;
  if (level.level > 0 || level.difficulty > 0)
    extra = ",\"level\":" + std::to_string(level.level) + ",\"name\":" + json::quote(level.name);
  if (level.routeLength > 0) extra += ",\"route_length\":" + json::number(level.routeLength);
  if (level.difficulty > 0)
    extra += ",\"maze_seed\":" + std::to_string(level.mazeSeed) + ",\"difficulty\":" + std::to_string(level.difficulty);
  return "{\"obs\":" + json::floatArray(obs) + extra + "}";
}

std::string encodeSetLevelReply(const LevelInfo& level) {
  return "{\"ok\":true,\"level\":" + std::to_string(level.level) + ",\"name\":" + json::quote(level.name) + "}";
}

std::string encodeStepReply(const rl::StepResult& r) {
  return "{\"obs\":" + json::floatArray(r.obs) + ",\"reward\":" + json::number(r.reward) +
         ",\"done\":" + (r.done ? "true" : "false") + ",\"truncated\":" + (r.truncated ? "true" : "false") +
         ",\"event\":" + json::quote(r.event) + (r.progress >= 0 ? ",\"progress\":" + json::number(r.progress) : "") + "}";
}

std::string encodeOk() { return "{\"ok\":true}"; }
std::string encodeError(const std::string& message) { return "{\"error\":" + json::quote(message) + "}"; }

}  // namespace proto
