#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>
namespace side2::ui {
using Tint = uint32_t; // RRGGBBAA
struct Rect {
  float x{}, y{}, w{}, h{};
  bool contains(float px, float py) const {
    return px >= x && py >= y && px < x + w && py < y + h;
  }
  bool operator==(const Rect &) const = default;
};
struct Quad {
  Rect box;
  float uv[4]{};
  Tint color;
  float radius{}, shear{};
  Tint secondary{};
  uint32_t kind{}; // 1 border, 2 vertical or 3 horizontal gradient, 4 shadow, 5
                   // segment
  float width{};
};
struct Batch {
  Rect clip;
  uint32_t first{}, count{};
};
struct Scene {
  std::vector<Quad> quads;
  std::vector<Batch> batches;
  std::vector<Rect> clips;
  Scene(int w, int h) : clips{{0, 0, float(w), float(h)}} {}
  void push(Rect r) {
    auto p = clips.back();
    float x = std::max(r.x, p.x), y = std::max(r.y, p.y);
    clips.push_back({x, y, std::max(0.f, std::min(r.x + r.w, p.x + p.w) - x),
                     std::max(0.f, std::min(r.y + r.h, p.y + p.h) - y)});
  }
  void pop() {
    if (clips.size() > 1)
      clips.pop_back();
  }
  void add(Quad q) {
    auto c = clips.back(), b = q.box;
    if (c.w <= 0 || c.h <= 0 || b.w <= 0 || b.h <= 0 || b.x >= c.x + c.w ||
        b.x + b.w + q.shear <= c.x || b.y >= c.y + c.h || b.y + b.h <= c.y)
      return;
    if (batches.empty() || batches.back().clip != c)
      batches.push_back({c, uint32_t(quads.size()), 0});
    ++batches.back().count;
    quads.push_back(q);
  }
  void rect(Rect r, Tint color, float radius = 0) {
    add({r, {}, color, radius, 0});
  }
};
} // namespace side2::ui
