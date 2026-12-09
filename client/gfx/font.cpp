#include "client/gfx/font.hpp"
#include <fontconfig/fontconfig.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include <hb-ft.h>
#include <map>
#include <stdexcept>
#include <tuple>
namespace side2::ui {
namespace {
std::string match(uint32_t cp) {
  FcPattern *p = FcPatternCreate();
  FcPatternAddString(p, FC_FAMILY, (const FcChar8 *)"monospace");
  if (cp) {
    auto chars = FcCharSetCreate();
    FcCharSetAddChar(chars, cp);
    FcPatternAddCharSet(p, FC_CHARSET, chars);
    FcCharSetDestroy(chars);
  }
  FcConfigSubstitute(nullptr, p, FcMatchPattern);
  FcDefaultSubstitute(p);
  FcResult result;
  auto f = FcFontMatch(nullptr, p, &result);
  FcPatternDestroy(p);
  FcChar8 *path = nullptr;
  std::string out;
  if (f && FcPatternGetString(f, FC_FILE, 0, &path) == FcResultMatch)
    out = (const char *)path;
  if (f)
    FcPatternDestroy(f);
  return out;
}
uint32_t scalar(std::string_view s, size_t &i) {
  unsigned c = (unsigned char)s[i++];
  if (c < 128)
    return c;
  int n = c < 224 ? 1 : c < 240 ? 2 : 3;
  c &= (1u << (6 - n)) - 1;
  while (n-- && i < s.size())
    c = (c << 6) | ((unsigned char)s[i++] & 63);
  return c;
}
struct Face {
  FT_Face ft{};
  hb_font_t *hb{};
  float scale{1};
  ~Face() {
    if (hb)
      hb_font_destroy(hb);
    if (ft)
      FT_Done_Face(ft);
  }
};
struct Placement {
  Face *face;
  unsigned glyph;
  size_t cluster;
  float dx, dy, advance;
};
struct Glyph {
  int x{}, y{}, w{}, h{}, left{}, top{};
};
} // namespace
struct Font::Impl {
  FT_Library ft{};
  int size{}, x = 1, y = 1, shelf{};
  bool full{};
  std::map<std::string, Face> faces;
  std::map<uint32_t, Face *> fallbacks;
  std::map<std::pair<Face *, unsigned>, Glyph> glyphs;
  Face *base{};
  std::map<std::string, std::vector<Placement>, std::less<>> runs;
  std::vector<Placement> shape(std::string_view);
  Impl() {
    if (FT_Init_FreeType(&ft))
      throw std::runtime_error("FreeType initialization failed");
  }
  ~Impl() {
    faces.clear();
    FT_Done_FreeType(ft);
  }
  Face &load(const std::string &path) {
    auto [it, fresh] = faces.try_emplace(path);
    auto &f = it->second;
    if (fresh) {
      if (FT_New_Face(ft, path.c_str(), 0, &f.ft))
        throw std::runtime_error("cannot open font " + path);
      if (FT_Set_Pixel_Sizes(f.ft, 0, size)) {
        if (!f.ft->num_fixed_sizes || FT_Select_Size(f.ft, 0))
          throw std::runtime_error("font has no usable size");
        f.scale = float(size) / f.ft->size->metrics.y_ppem;
      }
      f.hb = hb_ft_font_create_referenced(f.ft);
    }
    return f;
  }
  Face *face(uint32_t cp) {
    if (FT_Get_Char_Index(base->ft, cp) || cp == 0xfe0f || cp == 0x200d)
      return base;
    auto [it, fresh] = fallbacks.try_emplace(cp, base);
    if (fresh) {
      auto path = match(cp);
      if (!path.empty())
        it->second = &load(path);
    }
    return it->second;
  }
  Glyph raster(Font &font, Face &f, unsigned index) {
    auto key = std::make_pair(&f, index);
    if (auto it = glyphs.find(key); it != glyphs.end())
      return it->second;
    if (FT_Load_Glyph(f.ft, index, FT_LOAD_RENDER | FT_LOAD_COLOR))
      return {};
    auto slot = f.ft->glyph;
    auto &b = slot->bitmap;
    int w = std::lround(b.width * f.scale), h = std::lround(b.rows * f.scale);
    if (x + w + 1 > atlas_size) {
      x = 1;
      y += shelf + 1;
      shelf = 0;
    }
    if (y + h + 1 > atlas_size || w + 2 > atlas_size) {
      full = true;
      return {};
    }
    Glyph g{x,
            y,
            w,
            h,
            int(std::lround(slot->bitmap_left * f.scale)),
            int(std::lround(slot->bitmap_top * f.scale))};
    for (int j = 0; j < h; ++j)
      for (int i = 0; i < w; ++i) {
        int sx = i * b.width / w, sy = j * b.rows / h;
        auto row = b.buffer + sy * b.pitch;
        uint8_t v = b.pixel_mode == FT_PIXEL_MODE_BGRA ? row[4 * sx + 3]
                    : b.pixel_mode == FT_PIXEL_MODE_MONO
                        ? ((row[sx / 8] & (128 >> (sx % 8))) ? 255 : 0)
                        : row[sx];
        font.pixels[(y + j) * atlas_size + x + i] = v;
      }
    x += w + 1;
    shelf = std::max(shelf, h);
    glyphs[key] = g;
    if (w && h)
      font.dirty = true;
    return g;
  }
};
Font::Font(std::string path, int px)
    : pixels(atlas_size * atlas_size), impl(std::make_unique<Impl>()) {
  impl->size = px;
  auto &f = impl->load(path.empty() ? match(0) : path);
  impl->base = &f;
  FT_Load_Char(f.ft, 'M', FT_LOAD_DEFAULT);
  cell = std::max(1, int((f.ft->glyph->advance.x + 32) / 64));
  ascent = (f.ft->size->metrics.ascender + 63) / 64;
  line = std::max(px, int((f.ft->size->metrics.height + 63) / 64)) + 2;
}
Font::~Font() = default;
void Font::begin_frame() {
  if (impl->full) {
    impl->glyphs.clear();
    impl->x = impl->y = 1;
    impl->shelf = 0;
    impl->full = false;
    std::fill(pixels.begin(), pixels.end(), 0);
    dirty = true;
  }
}
std::vector<Placement> Font::Impl::shape(std::string_view s) {
  std::vector<Placement> placements;
  size_t start = 0;
  while (start < s.size()) {
    size_t end = start;
    Face *face = this->face(scalar(s, end));
    while (end < s.size()) {
      size_t next = end;
      auto cp = scalar(s, next);
      if (cp != 0xfe0f && cp != 0x200d && this->face(cp) != face)
        break;
      end = next;
    }
    auto b = hb_buffer_create();
    hb_buffer_add_utf8(b, s.data() + start, end - start, 0, end - start);
    hb_buffer_guess_segment_properties(b);
    hb_shape(face->hb, b, nullptr, 0);
    unsigned count = 0;
    auto info = hb_buffer_get_glyph_infos(b, &count);
    auto p = hb_buffer_get_glyph_positions(b, &count);
    for (unsigned i = 0; i < count; ++i) {
      float unit = face->scale / 64.f;
      placements.push_back({face, info[i].codepoint, start + info[i].cluster,
                            p[i].x_offset * unit, p[i].y_offset * unit,
                            p[i].x_advance * unit});
    }
    hb_buffer_destroy(b);
    start = end;
  }
  return placements;
}
float Font::text(Scene *scene, float x, float y, std::string_view s, Tint color,
                 bool bold, bool italic, float max_width,
                 const std::vector<Tint> *byte_colors) {
  const float origin = x;
  // Cache short shaped runs shared by cells and pane labels. Cache entries
  // reference font glyphs, so atlas repacking does not invalidate them.
  std::vector<Placement> long_run;
  const std::vector<Placement> *run;
  if (s.size() <= 128) {
    auto it = impl->runs.find(s);
    if (it == impl->runs.end()) {
      if (impl->runs.size() >= 4096)
        impl->runs.clear();
      it = impl->runs.emplace(s, impl->shape(s)).first;
    }
    run = &it->second;
  } else {
    long_run = impl->shape(s);
    run = &long_run;
  }
  for (const auto &placed : *run) {
    if (scene) {
      auto g = impl->raster(*this, *placed.face, placed.glyph);
      float left = x + g.left + placed.dx;
      float top = y + ascent - g.top - placed.dy;
      float w = g.w, h = g.h;
      if (max_width > 0 && w > max_width) {
        h *= max_width / w;
        w = max_width;
        top = y + (line - h) / 2;
      }
      constexpr float uv = 1.f / atlas_size;
      Quad q{{std::round(left), std::round(top), w, h},
             {g.x * uv, g.y * uv, (g.x + g.w) * uv, (g.y + g.h) * uv},
             byte_colors ? byte_colors->at(placed.cluster) : color,
             -1,
             italic ? h * .16f : 0};
      scene->add(q);
      if (bold) {
        q.box.x += 1;
        scene->add(q);
      }
    }
    x += placed.advance;
  }
  return x - origin;
}
} // namespace side2::ui
