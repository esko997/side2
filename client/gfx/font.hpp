#pragma once
#include "client/gfx/scene.hpp"
#include <memory>
#include <string>
#include <string_view>
#include <vector>
namespace side2::ui {
struct FontFamily {
  std::string family;
  bool monospace{};
};
std::vector<FontFamily> list_font_families(bool reload = false);

struct Font {
  static constexpr int atlas_size = 2048;
  explicit Font(std::string code_spec, int code_px,
                std::string ui_spec = {}, int ui_px = 0, float dpr = 1.0f);
  ~Font();
  float cell{}, line{}, ascent{};
  float ui_line{}, ui_ascent{};
  float dpr{1.0f};
  std::vector<uint8_t> pixels;
  bool dirty = true;
  int dirty_y_min{0}, dirty_y_max{atlas_size};
  void reconfigure(std::string code_spec, int code_px,
                   std::string ui_spec = {}, int ui_px = 0, float dpr = 1.0f);
  void begin_frame();
  float text(Scene *, float x, float y, std::string_view, Tint,
             bool bold = false, bool italic = false, float max_width = 0,
             const std::vector<Tint> *byte_colors = nullptr);
  float ui_text(Scene *, float x, float y, std::string_view, Tint,
                bool bold = false);

private:
  struct Impl;
  std::unique_ptr<Impl> impl;
};
} // namespace side2::ui
