// JSON + protocol encode/decode tests, including error replies.
#include <string>

#include "json.h"
#include "protocol.h"
#include "test_util.h"

static bool contains(const std::string& s, const std::string& part) { return s.find(part) != std::string::npos; }

static void testJson() {
  json::Value v;
  std::string err;
  CHECK(json::parse(R"({"a":1.5,"b":[true,false,null],"c":"x\"y\\z\né","d":{"e":-2e3}})", v, err));
  CHECK(v.isObject() && v.get("a")->number == 1.5);
  CHECK(v.get("b")->items.size() == 3 && v.get("b")->items[0].boolean && v.get("b")->items[2].isNull());
  CHECK(v.get("c")->text == "x\"y\\z\n\xC3\xA9");
  CHECK(v.get("d")->get("e")->number == -2000.0);
  CHECK(v.get("missing") == nullptr);
  CHECK(json::parse("  [ ]  ", v, err) && v.isArray() && v.items.empty());

  const char* bad[] = {"", "{", "[1,]", "{\"a\" 1}", "{\"a\":1}x", "tru", "\"open", "01x", "-", "1.", "{'a':1}"};
  for (const char* b : bad) {
    bool ok = json::parse(b, v, err);
    CHECK(!ok && !err.empty());
    if (ok) std::printf("  should have failed: %s\n", b);
  }
  // Quoting round trip.
  std::string tricky = "line1\nquote\" backslash\\ tab\t";
  CHECK(json::parse(json::quote(tricky), v, err) && v.text == tricky);
}

static void testRequests() {
  proto::Request r;
  CHECK(proto::decodeRequest(proto::encodeHello(), r).empty() && r.cmd == "hello");
  CHECK(proto::decodeRequest(proto::encodeReset(1234), r).empty() && r.cmd == "reset" && r.seed == 1234);
  CHECK(proto::decodeRequest(proto::encodeClose(), r).empty() && r.cmd == "close");
  // Floats survive the text round trip exactly.
  std::vector<float> action = {0.7f, -0.2f};
  CHECK(proto::encodeStep(action) == R"({"cmd":"step","action":[0.699999988,-0.200000003]})");
  CHECK(proto::decodeRequest(proto::encodeStep(action), r).empty() && r.cmd == "step" && r.action == action);
  std::vector<float> odd = {1.0f / 3.0f, -1e-7f};
  CHECK(proto::decodeRequest(proto::encodeStep(odd), r).empty() && r.action == odd);

  CHECK(contains(proto::decodeRequest("not json", r), "malformed"));
  CHECK(contains(proto::decodeRequest("[1,2]", r), "cmd"));
  CHECK(contains(proto::decodeRequest(R"({"cmd":"fly"})", r), "unknown"));
  CHECK(contains(proto::decodeRequest(R"({"cmd":"reset","seed":"x"})", r), "seed"));
  CHECK(contains(proto::decodeRequest(R"({"cmd":"step","action":[1,"a"]})", r), "numbers"));
  CHECK(contains(proto::decodeRequest(R"({"cmd":"step"})", r), "action"));
}

static void testReplies() {
  proto::HelloInfo h;
  CHECK(proto::decodeHello(R"({"ok":true,"protocol":1,"obs_size":11,"action_size":2,"control_hz":20})", h).empty());
  CHECK(h.obsSize == 11 && h.actionSize == 2 && h.controlHz == 20 && h.protocol == 1);
  CHECK(proto::decodeHello(proto::encodeHelloReply({1, 5, 3, 20}), h).empty() && h.obsSize == 5 && h.actionSize == 3);
  CHECK(contains(proto::decodeHello(R"({"ok":true,"protocol":2,"obs_size":11,"action_size":2,"control_hz":20})", h),
                 "mismatch"));
  CHECK(contains(proto::decodeHello(R"({"ok":true,"protocol":1})", h), "obs_size"));
  CHECK(contains(proto::decodeHello(R"({"error":"server busy"})", h), "server error: server busy"));
  CHECK(contains(proto::decodeHello("garbage", h), "bad reply"));

  std::vector<float> obs;
  CHECK(proto::decodeReset(R"({"obs":[0.5,1,-0.25]})", obs).empty() && obs.size() == 3 && obs[2] == -0.25f);
  CHECK(contains(proto::decodeReset(R"({"obs":"nope"})", obs), "obs"));

  rl::StepResult s;
  CHECK(proto::decodeStep(R"({"obs":[1,2],"reward":0.43,"done":false,"truncated":false,"event":"none"})", s).empty());
  CHECK(s.obs.size() == 2 && std::fabs(s.reward - 0.43f) < 1e-7f && !s.done && !s.truncated && s.event == "none");
  CHECK(proto::decodeStep(R"({"obs":[0],"reward":-5,"done":true,"truncated":false,"event":"wall_hit"})", s).empty());
  CHECK(s.done && s.event == "wall_hit" && s.reward == -5.0f);
  CHECK(contains(proto::decodeStep(R"({"obs":[0],"done":true,"truncated":false})", s), "reward"));
  CHECK(contains(proto::decodeStep(R"({"obs":[0],"reward":1,"done":1,"truncated":false})", s), "done"));
  CHECK(contains(proto::decodeStep(R"({"error":"no active episode: send reset first"})", s), "no active episode"));

  // Server-side encoders produce what the client decoders accept.
  rl::StepResult out;
  out.obs = {0.1f, 0.2f};
  out.reward = 1.25f;
  out.truncated = true;
  out.event = "timeout";
  CHECK(proto::decodeStep(proto::encodeStepReply(out), s).empty());
  CHECK(s.obs == out.obs && s.reward == 1.25f && s.truncated && !s.done && s.event == "timeout");
  CHECK(contains(proto::decodeReset(proto::encodeError("boom \"quoted\""), obs), "boom \"quoted\""));
}

int main() {
  testJson();
  testRequests();
  testReplies();
  TEST_MAIN_END();
}
