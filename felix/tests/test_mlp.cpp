// MLP tests: hand-computed values, determinism, save/load, and a reference
// model whose exact output bits are written below. If this test passes on
// the Raspberry Pi, the Pi computes the network bit-for-bit like the PC.
#include <cstdint>
#include <cstring>
#include <fstream>
#include <string>

#include "mlp.h"
#include "rng.h"
#include "test_util.h"

using namespace rl;

static std::uint32_t bitsOf(float f) {
  std::uint32_t b;
  std::memcpy(&b, &f, sizeof b);
  return b;
}

static void testPortableTanh() {
  double worst = 0.0;
  for (int i = -20000; i <= 20000; ++i) {
    float x = static_cast<float>(i) * 0.0007f;  // -14 .. 14
    double diff = std::fabs(double(portableTanh(x)) - std::tanh(double(x)));
    if (diff > worst) worst = diff;
  }
  std::printf("portableTanh max error vs std::tanh: %.3g\n", worst);
  CHECK(worst < 2e-7);
  CHECK(portableTanh(0.0f) == 0.0f);
  CHECK(portableTanh(50.0f) == 1.0f && portableTanh(-50.0f) == -1.0f);
}

static void testHandComputed() {
  // 2 inputs -> 2 hidden -> 1 output, weights chosen by hand.
  Mlp m({2, 2, 1});
  CHECK(m.params().size() == 2 * 2 + 2 + 2 * 1 + 1);
  m.params() = {0.5f, -1.0f, 0.25f, 0.75f,  // hidden weights (row per neuron)
                0.1f, -0.2f,                // hidden biases
                1.0f, -2.0f,                // output weights
                0.3f};                      // output bias
  std::vector<float> out = m.forward({1.0f, 2.0f});
  // h0 = tanh(0.1 + 0.5*1 - 1*2)    = tanh(-1.4) = -0.88535165
  // h1 = tanh(-0.2 + 0.25*1 + 0.75*2) = tanh(1.55) = 0.91378549
  // y  = tanh(0.3 + h0 - 2*h1)      = -0.98408807
  CHECK(out.size() == 1);
  CHECK_NEAR(out[0], -0.9840880656154912, 1e-6);
}

static void testDeterminism() {
  Mlp a({11, 16, 16, 2}), b({11, 16, 16, 2}), c({11, 16, 16, 2});
  a.initRandom(7);
  b.initRandom(7);
  c.initRandom(8);
  CHECK(a.params() == b.params());
  CHECK(a.params() != c.params());
  std::vector<float> obs = {0.1f, 0.2f, 0.3f, 1.0f, 0.5f, 0.2f, 0.1f, 0.3f, 0.95f, 0.8f, 0.5f};
  std::vector<float> y1 = a.forward(obs), y2 = a.forward(obs), y3 = b.forward(obs);
  CHECK(y1 == y2 && y1 == y3);
  CHECK(y1.size() == 2);
  for (float v : y1) CHECK(v >= -1.0f && v <= 1.0f);
}

static void testSaveLoadRoundTrip() {
  Mlp a({11, 16, 16, 2});
  a.initRandom(3);
  Rng rng(5);
  for (float& w : a.params()) w += 0.37f * rng.gaussian();  // awkward, non-round values
  a.params()[0] = 1e-30f;
  a.params()[1] = -123456.789f;
  std::string err;
  const std::string path = "roundtrip_model.tmp";
  CHECK(a.save(path, err));
  Mlp b;
  CHECK(Mlp::load(path, b, err));
  CHECK(b.layerSizes() == a.layerSizes());
  bool exact = b.params().size() == a.params().size();
  for (size_t i = 0; exact && i < a.params().size(); ++i) exact = bitsOf(a.params()[i]) == bitsOf(b.params()[i]);
  CHECK(exact);
  std::vector<float> obs(11, 0.25f);
  CHECK(a.forward(obs) == b.forward(obs));
  std::remove(path.c_str());

  // Broken files are rejected with a message.
  { std::ofstream f(path); f << "not-a-model 1\n"; }
  CHECK(!Mlp::load(path, b, err) && !err.empty());
  { std::ofstream f(path); f << "felix-mlp 1\nlayers 2\n2 1\nactivation tanh\nparams 3\n1 2\n"; }
  CHECK(!Mlp::load(path, b, err) && err.find("ends early") != std::string::npos);
  { std::ofstream f(path); f << "felix-mlp 9\n"; }
  CHECK(!Mlp::load(path, b, err) && err.find("version") != std::string::npos);
  // Files saved before the F.E.L.I.X. rename start with the old name; they still load.
  { std::ofstream f(path); f << "robot-ai-mlp 1\nlayers 2\n2 1\nactivation tanh\nparams 3\n1 2 0.5\n"; }
  CHECK(Mlp::load(path, b, err) && b.inputSize() == 2);
  std::remove(path.c_str());
  CHECK(!Mlp::load("does/not/exist.txt", b, err));
}

static void testReferenceModel() {
  // data/reference_model.txt was saved on the development PC. These are the
  // exact output bits that PC produced; every machine must reproduce them.
  Mlp m;
  std::string err;
  CHECK(Mlp::load("data/reference_model.txt", m, err));
  if (!err.empty()) std::printf("  %s\n", err.c_str());
  if (m.inputSize() != 11) return;
  const std::uint32_t expected[3][2] = {
      {0x3f40fe8cu, 0x3f0ac729u},  // 0.753884077 0.542101443
      {0xbef19447u, 0xbf5702ebu},  // -0.471834391 -0.839888275
      {0x3f742d71u, 0x3ee8bcd7u},  // 0.953818381 0.454565734
  };
  Rng rng(99);
  for (int k = 0; k < 3; ++k) {
    std::vector<float> obs(11);
    for (float& v : obs) v = rng.uniform(-1.0f, 1.0f);
    std::vector<float> out = m.forward(obs);
    std::printf("reference input %d -> %08x %08x\n", k, bitsOf(out[0]), bitsOf(out[1]));
    CHECK(bitsOf(out[0]) == expected[k][0] && bitsOf(out[1]) == expected[k][1]);
  }
}

int main() {
  testPortableTanh();
  testHandComputed();
  testDeterminism();
  testSaveLoadRoundTrip();
  testReferenceModel();
  TEST_MAIN_END();
}
