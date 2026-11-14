#include "agents.h"

#include <algorithm>
#include <cmath>

namespace rl {

namespace {
float clamp1(float v) { return std::max(-1.0f, std::min(1.0f, v)); }
}  // namespace

std::vector<float> RandomAgent::act(const std::vector<float>&, bool) {
  std::vector<float> a(static_cast<size_t>(size_));
  for (float& v : a) v = rng_.uniform(-1.0f, 1.0f);
  return a;
}

std::vector<float> ScriptedAgent::act(const std::vector<float>& obs, bool) {
  if (obs.size() < 11) return {0.0f, 0.0f};  // not the maze layout: do nothing
  // Bearing to the waypoint in radians; positive = waypoint is to the right.
  float bearing = std::atan2(obs[7], obs[8]);
  float turn = clamp1(2.0f * bearing);

  // Drive forward only when roughly facing the waypoint.
  float forward = 0.0f;
  if (std::fabs(bearing) < 0.35f) forward = 1.0f;
  else if (std::fabs(bearing) < 1.0f) forward = 0.4f;

  // Slow down when the front ray sees a wall close ahead (obs 3 = ray at 0 deg,
  // distance / 6 cells).
  float frontCells = obs[3] * 6.0f;
  if (frontCells < 1.0f) forward = std::min(forward, 0.3f);
  return {forward, turn};
}

std::vector<float> MlpAgent::act(const std::vector<float>& obs, bool) {
  std::vector<float> a = net_.forward(obs);
  for (float& v : a) v = clamp1(v);
  return a;
}

}  // namespace rl
