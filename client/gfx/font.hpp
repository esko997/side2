#pragma once
#include "client/gfx/scene.hpp"
#include <memory>
#include <string>
#include <string_view>
namespace side2::ui {
struct Font {
  static constexpr int atlas_size = 2048;
  explicit Font(std::string path, int pixels);
  ~Font();
  int cell{}, line{}, ascent{};
  std::vector<uint8_t> pixels;
  bool dirty = true;
  void begin_frame();
  float text(Scene *, float x, float y, std::string_view, Tint,
             bool bold = false, bool italic = false, float max_width = 0,
             const std::vector<Tint> *byte_colors = nullptr);

private:
  struct Impl;
  std::unique_ptr<Impl> impl;
};
} // namespace side2::ui
