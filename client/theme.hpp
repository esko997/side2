#pragma once
// Color palette shared between the Lua theme system (lua/ui/themes.lua) and
// the C++ painters in client/panes.cpp. Defaults are the "slate-cyan" preset,
// i.e. exactly the tints panes.cpp hard-coded before theming.
//
// Lua pushes a theme with side2.system.set_theme(flat), where `flat` maps
// dotted keys ("syntax.keyword", "terminal.ansi.3", "editor.gutter_fg", ...)
// to 0xRRGGBBAA numbers; feed each pair to theme_assign().
#include "gfx/scene.hpp"
#include <array>
#include <charconv>
#include <cstddef>
#include <string>
#include <string_view>

namespace side2::ui {

struct ThemePalette {
  // Indexed like the highlighter kinds: Keyword, Type, Function, String,
  // Comment, Number, Operator, Property, Constant.
  std::array<Tint, 9> syntax{0xc792eaff, 0x4fd6beff, 0x82aaffff,
                             0xc3e88dff, 0x697b8cff, 0xff9e64ff,
                             0x89ddffff, 0x7dcfffff, 0xf7768eff};
  // ANSI 0..15; indices 16..255 stay the computed xterm cube / gray ramp.
  std::array<Tint, 16> ansi{0x171a20ff, 0xe06c75ff, 0x98c379ff, 0xe5c07bff,
                            0x61afefff, 0xc678ddff, 0x56b6c2ff, 0xabb2bfff,
                            0x667080ff, 0xff858eff, 0xb0db92ff, 0xf8d99aff,
                            0x86caffff, 0xdc9aefff, 0x7cd8dfff, 0xe6eaf1ff};
  Tint terminal_fg = 0xdde4eaff;        // default cell foreground
  Tint terminal_bg = 0x11161bff;        // default cell background
  Tint terminal_cursor = 0x91e8c3ff;    // caret (alpha is applied per style)
  Tint terminal_selection = 0x94dec344; // mouse selection overlay
  Tint editor_fg = 0xdde4eaff;          // plain text ("ink")
  Tint editor_bg = 0x171c22ff;          // pane backdrop (drawn by Lua today)
  Tint editor_cursor = 0x89d6baff;
  Tint editor_selection = 0x39546bff;
  Tint gutter_bg = 0x161c22ff;
  Tint gutter_separator = 0x26313bff;
  Tint gutter_fg = 0x56646fff;
  Tint gutter_current = 0xc8d3dcff; // number of the cursor line
  float min_contrast = 4.0f;        // WCAG terminal fg/bg contrast floor (0 = off)
  bool dark = true;
  std::string name = "slate-cyan";
};

inline constexpr std::array<std::string_view, 9> theme_syntax_keys{
    "keyword", "type",     "func",     "string",  "comment",
    "number",  "operator", "property", "constant"};

// Process-wide active palette (one UI VM drives every window).
inline ThemePalette &theme() {
  static ThemePalette palette;
  return palette;
}

// Replace a tint's alpha (e.g. caret 0x66 / 0x33 variants).
constexpr Tint with_alpha(Tint t, uint8_t a) { return (t & 0xffffff00u) | a; }

// Set one dotted key; returns false for unknown keys (callers may ignore).
inline bool theme_assign(ThemePalette &p, std::string_view key, Tint v) {
  auto rest = [&](std::string_view prefix, std::string_view &out) {
    if (key.substr(0, prefix.size()) != prefix)
      return false;
    out = key.substr(prefix.size());
    return true;
  };
  std::string_view k;
  if (rest("syntax.", k)) {
    for (std::size_t i = 0; i < theme_syntax_keys.size(); ++i)
      if (theme_syntax_keys[i] == k) {
        p.syntax[i] = v;
        return true;
      }
    return false;
  }
  if (rest("terminal.ansi.", k)) {
    unsigned idx = 0;
    auto [end, ec] = std::from_chars(k.data(), k.data() + k.size(), idx);
    if (ec != std::errc{} || end != k.data() + k.size() || idx >= 16)
      return false;
    p.ansi[idx] = v;
    return true;
  }
  struct Field {
    std::string_view key;
    Tint ThemePalette::*member;
  };
  static constexpr Field fields[] = {
      {"terminal.fg", &ThemePalette::terminal_fg},
      {"terminal.bg", &ThemePalette::terminal_bg},
      {"terminal.cursor", &ThemePalette::terminal_cursor},
      {"terminal.selection", &ThemePalette::terminal_selection},
      {"editor.fg", &ThemePalette::editor_fg},
      {"editor.bg", &ThemePalette::editor_bg},
      {"editor.cursor", &ThemePalette::editor_cursor},
      {"editor.selection", &ThemePalette::editor_selection},
      {"editor.gutter_bg", &ThemePalette::gutter_bg},
      {"editor.gutter_separator", &ThemePalette::gutter_separator},
      {"editor.gutter_fg", &ThemePalette::gutter_fg},
      {"editor.gutter_current", &ThemePalette::gutter_current},
  };
  for (const auto &f : fields)
    if (f.key == key) {
      p.*(f.member) = v;
      return true;
    }
  return false;
}

} // namespace side2::ui
