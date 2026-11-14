// The whole "test framework": CHECK(condition) counts and reports failures,
// and TEST_MAIN_END returns a non-zero exit code if anything failed.
#pragma once
#include <cmath>
#include <cstdio>

static int g_checks = 0;
static int g_failures = 0;

#define CHECK(cond)                                                         \
  do {                                                                      \
    ++g_checks;                                                             \
    if (!(cond)) {                                                          \
      ++g_failures;                                                         \
      std::printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);           \
    }                                                                       \
  } while (0)

#define CHECK_NEAR(a, b, tol) CHECK(std::fabs(double(a) - double(b)) <= (tol))

#define TEST_MAIN_END()                                                     \
  std::printf("%d checks, %d failures\n", g_checks, g_failures);            \
  return g_failures == 0 ? 0 : 1
