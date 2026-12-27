// Saafke/FSRCNN_Tensorflow FSRCNN-small_x2, Apache-2.0 (assets/models).
#include <algorithm>
#include <cstring>
#include <thread>
#include <vector>

namespace {
constexpr unsigned char bytes[] = {
#include "weights.inc"
};
float weights[1622];
static_assert(sizeof(bytes) == sizeof(weights));
const bool initialized = (std::memcpy(weights, bytes, sizeof(bytes)), true);

template <int N>
inline void add(float *__restrict z, float x, const float *__restrict k) {
  for (int i = 0; i < N; ++i)
    z[i] += x * k[i];
}
template <int N> inline void activate(float *z, const float *bias) {
  for (int i = 0; i < N; ++i) {
    float a = z[i] + bias[i];
    z[i] = a < 0 ? a * bias[N + i] : a;
  }
}

// Each stripe computes one extra feature row on either side for conv3.
void stripe(const float *in, int w, int h, float *out, int start, int end,
            float *mid) {
  const int first = std::max(0, start - 1);
  for (int y = first; y < std::min(h, end + 1); ++y)
    for (int x = 0; x < w; ++x) {
      float a[32] = {};
      for (int j = -2; j <= 2; ++j)
        if (unsigned(y + j) < unsigned(h))
          for (int i = -2; i <= 2; ++i)
            if (unsigned(x + i) < unsigned(w))
              add<32>(a, in[(y + j) * w + x + i],
                      weights + ((j + 2) * 5 + i + 2) * 32);
      activate<32>(a, weights + 800);
      float *b = mid + ((y - first) * w + x) * 5;
      std::fill_n(b, 5, 0.f);
      for (int i = 0; i < 32; ++i)
        add<5>(b, a[i], weights + 864 + i * 5);
      activate<5>(b, weights + 1024);
    }
  for (int y = start; y < end; ++y)
    for (int x = 0; x < w; ++x) {
      float c[5] = {}, d[32] = {}, e[4] = {};
      for (int j = -1; j <= 1; ++j)
        if (unsigned(y + j) < unsigned(h))
          for (int i = -1; i <= 1; ++i)
            if (unsigned(x + i) < unsigned(w)) {
              const float *b = mid + ((y + j - first) * w + x + i) * 5;
              for (int k = 0; k < 5; ++k)
                add<5>(c, b[k],
                       weights + 1034 + ((j + 1) * 3 + i + 1) * 25 + k * 5);
            }
      activate<5>(c, weights + 1259);
      for (int i = 0; i < 5; ++i)
        add<32>(d, c[i], weights + 1269 + i * 32);
      activate<32>(d, weights + 1429);
      for (int i = 0; i < 32; ++i)
        add<4>(e, d[i], weights + 1493 + i * 4);
      for (int i = 0; i < 4; ++i)
        out[(2 * y + i / 2) * 2 * w + 2 * x + i % 2] =
            std::clamp(e[i] + weights[1621], 0.f, 1.f);
    }
}
} // namespace

extern "C" __attribute__((visibility("default"))) void
fsrcnn_small_x2_run(const float *in, int w, int h, float *out) {
  if (!in || !out || w <= 0 || h <= 0 || w > 4096 || h > 4096)
    return;
  thread_local std::vector<float> scratch;
  const int stride = ((h + 3) / 4 + 2) * w * 5;
  scratch.resize(4 * stride);
  auto run = [=](int i, float *buf) {
    stripe(in, w, h, out, i * h / 4, (i + 1) * h / 4, buf);
  };
  std::thread workers[3];
  for (int i = 0; i < 3; ++i)
    workers[i] = std::thread(run, i, scratch.data() + stride * i);
  run(3, scratch.data() + stride * 3);
  for (auto &t : workers)
    t.join();
}
