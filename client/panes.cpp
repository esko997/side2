#include "client/panes.hpp"
#include <ghostty/vt/key/event.h>
namespace side2::ui {
namespace {
size_t prev(std::string_view s, size_t n) {
  if (n)
    --n;
  while (n && ((unsigned char)s[n] & 192) == 128)
    --n;
  return n;
}
size_t next(std::string_view s, size_t n) {
  if (n < s.size())
    ++n;
  while (n < s.size() && ((unsigned char)s[n] & 192) == 128)
    ++n;
  return n;
}
size_t line_start(std::string_view s, size_t n) {
  if (!n)
    return 0;
  auto p = s.rfind('\n', n - 1);
  return p == s.npos ? 0 : p + 1;
}
size_t line_end(std::string_view s, size_t n) {
  auto p = s.find('\n', n);
  return p == s.npos ? s.size() : p;
}
size_t vertical(std::string_view s, size_t pos, bool down) {
  size_t start = line_start(s, pos), dest = start, limit = line_end(s, pos),
         count = 0;
  for (size_t i = start; i < pos; i = next(s, i))
    ++count;
  if (down) {
    if (limit == s.size())
      return pos;
    dest = limit + 1;
  } else {
    if (!start)
      return pos;
    dest = line_start(s, start - 1);
  }
  limit = line_end(s, dest);
  while (count-- && dest < limit)
    dest = next(s, dest);
  return dest;
}
std::string expand(std::string_view s) {
  std::string out;
  int column = 0;
  for (size_t i = 0; i < s.size();) {
    auto n = next(s, i);
    if (s[i] == '\t') {
      int width = 4 - column % 4;
      out.append(width, ' ');
      column += width;
    } else {
      out.append(s.substr(i, n - i));
      ++column;
    }
    i = n;
  }
  return out;
}
std::string utf8(const Cell &c) {
  std::string s;
  for (unsigned p : c.grapheme) {
    if (p < 128)
      s += char(p);
    else {
      int n = p < 2048 ? 1 : p < 65536 ? 2 : 3;
      s += char((n == 1 ? 192 : n == 2 ? 224 : 240) | (p >> (6 * n)));
      while (n--)
        s += char(128 | ((p >> (6 * n)) & 63));
    }
  }
  return s;
}
Tint paint(Color c, Tint fallback) {
  if (c.tag == ColorTag::Default)
    return fallback;
  auto rgb = [](int r, int g, int b) {
    return (uint32_t(r) << 24) | (g << 16) | (b << 8) | 255;
  };
  if (c.tag == ColorTag::RGB)
    return rgb(c.r, c.g, c.b);
  constexpr Tint palette[] = {0x171a20ff, 0xe06c75ff, 0x98c379ff, 0xe5c07bff,
                              0x61afefff, 0xc678ddff, 0x56b6c2ff, 0xabb2bfff,
                              0x667080ff, 0xff858eff, 0xb0db92ff, 0xf8d99aff,
                              0x86caffff, 0xdc9aefff, 0x7cd8dfff, 0xe6eaf1ff};
  int i = c.index;
  if (i < 16)
    return palette[i];
  if (i >= 232) {
    int v = 8 + (i - 232) * 10;
    return rgb(v, v, v);
  }
  i -= 16;
  auto level = [](int v) { return v ? 55 + 40 * v : 0; };
  return rgb(level(i / 36), level(i / 6 % 6), level(i % 6));
}
uint32_t physical_key(SDL_Scancode s) {
  if (s >= SDL_SCANCODE_A && s <= SDL_SCANCODE_Z)
    return GHOSTTY_KEY_A + (s - SDL_SCANCODE_A);
  if (s >= SDL_SCANCODE_1 && s <= SDL_SCANCODE_9)
    return GHOSTTY_KEY_DIGIT_1 + (s - SDL_SCANCODE_1);
  if (s >= SDL_SCANCODE_F1 && s <= SDL_SCANCODE_F12)
    return GHOSTTY_KEY_F1 + (s - SDL_SCANCODE_F1);
  switch (s) {
#define MAP(a, b)                                                              \
  case SDL_SCANCODE_##a:                                                       \
    return GHOSTTY_KEY_##b
    MAP(0, DIGIT_0);
    MAP(RETURN, ENTER);
    MAP(KP_ENTER, NUMPAD_ENTER);
    MAP(ESCAPE, ESCAPE);
    MAP(TAB, TAB);
    MAP(SPACE, SPACE);
    MAP(BACKSPACE, BACKSPACE);
    MAP(DELETE, DELETE);
    MAP(UP, ARROW_UP);
    MAP(DOWN, ARROW_DOWN);
    MAP(LEFT, ARROW_LEFT);
    MAP(RIGHT, ARROW_RIGHT);
    MAP(HOME, HOME);
    MAP(END, END);
    MAP(PAGEUP, PAGE_UP);
    MAP(PAGEDOWN, PAGE_DOWN);
    MAP(INSERT, INSERT);
    MAP(MINUS, MINUS);
    MAP(EQUALS, EQUAL);
    MAP(LEFTBRACKET, BRACKET_LEFT);
    MAP(RIGHTBRACKET, BRACKET_RIGHT);
    MAP(BACKSLASH, BACKSLASH);
    MAP(SEMICOLON, SEMICOLON);
    MAP(APOSTROPHE, QUOTE);
    MAP(GRAVE, BACKQUOTE);
    MAP(COMMA, COMMA);
    MAP(PERIOD, PERIOD);
    MAP(SLASH, SLASH);
#undef MAP
  default:
    return 0;
  }
}
} // namespace
std::string cell_text(const Cell &c) { return utf8(c); }
void Panes::editor(Scene &scene, Font &f, Rect box) {
  editor_box = box;
  scene.push(box);
  const auto &b = ws.buffer;
  if (last_drawn_buffer != b.buffer_id && !navigated) {
    selection_start = selection_end = 0;
  }
  last_drawn_buffer = b.buffer_id;
  navigated = false;
  auto s = std::string_view(b.text);
  size_t cursor = std::min<size_t>(b.cursor_byte_offset, s.size());
  int caret_line = std::count(s.begin(), s.begin() + cursor, '\n');
  int visible = std::max(1, int(box.h) / f.line);
  float cx = f.text(
      nullptr, 0, 0,
      expand(s.substr(line_start(s, cursor), cursor - line_start(s, cursor))),
      0);
  if (follow) {
    editor_top = std::clamp(editor_top, std::max(0, caret_line - visible + 1),
                            caret_line);
    editor_left =
        std::max(0, int(std::clamp<float>(
                        editor_left, cx - std::max(1.f, box.w - f.cell), cx)));
  }
  size_t offset = 0;
  for (int i = 0; i < editor_top && offset < s.size(); ++i)
    offset = std::min(s.size(), line_end(s, offset) + 1);
  if (highlights.buffer_id != b.buffer_id ||
      highlights.buffer_rev != b.buffer_rev || highlight_top != editor_top ||
      highlight_count != visible + 1) {
    auto requested = b.buffer_rev;
    auto result = std::get<BufferHighlights>(ws.request(BufferHighlightsRead{
        b.buffer_id, uint32_t(editor_top), uint32_t(visible + 1)}));
    if (result.buffer_rev != requested || requested != b.buffer_rev)
      return scene.pop();
    highlights = std::move(result);
    highlight_top = editor_top;
    highlight_count = visible + 1;
  }
  auto span = highlights.spans.begin();
  int extra_rows = 0;
  for (int row = 0; row + extra_rows <= visible; ++row) {
    auto end = line_end(s, offset);
    float y = box.y + (row + extra_rows) * f.line;
    auto virtual_line = [&](std::string_view text, Tint bg, Tint fg) {
      if (y < box.y + box.h) {
        scene.rect({box.x, y, box.w, float(f.line)}, bg);
        f.text(&scene, box.x - editor_left, y, text, fg);
      }
      y += f.line;
      ++extra_rows;
    };
    for (const auto &proposal : ws.proposals.proposals)
      for (const auto &h : proposal.hunks) {
        if (h.start_byte >= offset && h.start_byte <= end) {
          virtual_line("[proposal: " + proposal.label +
                           "]  Space ha: accept   Space hr: reject",
                       0x303e48ff, 0xcad8dfff);
          std::string_view replacement = h.replacement_utf8;
          while (!replacement.empty() && y < box.y + box.h) {
            auto nl = replacement.find('\n');
            virtual_line(expand(replacement.substr(0, nl)), 0x274038ff,
                         0xa7dec5ff);
            if (nl == replacement.npos)
              break;
            replacement.remove_prefix(nl + 1);
          }
        }
        if (h.start_byte <= end && h.end_byte > offset &&
            h.start_byte != h.end_byte)
          scene.rect({box.x, y, box.w, float(f.line)}, 0x492f37ff);
      }
    if (selection_buffer == b.buffer_id && selection_start <= end &&
        selection_end > offset && selection_end > selection_start) {
      auto width_to = [&](size_t p) {
        return f.text(
            nullptr, 0, 0,
            expand(s.substr(offset, std::clamp(p, offset, end) - offset)), 0);
      };
      float left = width_to(selection_start);
      float right =
          width_to(selection_end) + (selection_end > end ? f.cell : 0);
      scene.rect({box.x - editor_left + left, y, right - left, float(f.line)},
                 0x39546bff);
    }
    auto line_text = expand(s.substr(offset, end - offset));
    constexpr Tint ink = 0xdde4eaff;
    std::vector<Tint> colors;
    while (span != highlights.spans.end() && span->end_byte <= offset)
      ++span;
    if (span != highlights.spans.end() && span->start_byte < end) {
      constexpr Tint palette[] = {0xc3a6dfff, 0x94dec3ff, 0x9bc4f0ff,
                                  0xddc384ff, 0x84948fff, 0xe0a587ff,
                                  0xa6bcd0ff, 0x9acfd1ff, 0xe4aed0ff};
      int col = 0;
      for (size_t i = offset; i < end;) {
        while (span != highlights.spans.end() && span->end_byte <= i)
          ++span;
        Tint tint = span != highlights.spans.end() && span->start_byte <= i
                        ? palette[unsigned(span->kind)]
                        : ink;
        auto n = next(s, i);
        int width = s[i] == '\t' ? 4 - col % 4 : 1;
        colors.insert(colors.end(), s[i] == '\t' ? width : n - i, tint);
        col += width;
        i = n;
      }
    }
    f.text(&scene, box.x - editor_left, y, line_text, ink, false, false, 0,
           colors.empty() ? nullptr : &colors);
    for (const auto &a : ws.annotations.items)
      if (a.line == unsigned(editor_top + row + 1)) {
        float width =
            std::min(box.w * .48f, f.text(nullptr, 0, 0, a.text, 0) + 12);
        scene.rect({box.x + box.w - width, y, width, float(f.line)}, 0x344a50ff,
                   3);
        scene.push({box.x + box.w - width, y, width, float(f.line)});
        f.text(&scene, box.x + box.w - width + 5, y, a.text, 0xb3dedcff);
        scene.pop();
      }
    unsigned line_number = editor_top + row + 1;
    for (auto &diag : ws.diagnostics.items)
      if (diag.line <= line_number && diag.end_line >= line_number) {
        auto xpos = [&](uint32_t col) {
          size_t p = offset;
          for (uint32_t i = 1; i < col && p < end; ++i)
            p = next(s, p);
          return f.text(nullptr, 0, 0, expand(s.substr(offset, p - offset)), 0);
        };
        float left = diag.line == line_number ? xpos(diag.col) : 0,
              right = diag.end_line == line_number ? xpos(diag.end_col)
                                                   : xpos(UINT32_MAX);
        scene.rect({box.x - editor_left + left, y + f.line - 2,
                    std::max(2.f, right - left), 1.5f},
                   diag.severity == 1 ? 0xe89b9bff : 0xe4c084ff);
      }
    if (ws.focus == "editor" && caret_line == row + editor_top)
      scene.rect({box.x + cx - editor_left, y, 2, float(f.line)}, 0x89d6baff);
    if (end == s.size())
      break;
    offset = end + 1;
  }
  scene.pop();
}
void Panes::terminal(Scene &scene, Font &f, Rect box) {
  terminal_box = box;
  scene.push(box);
  auto &t = ws.screen;
  if (drives_size)
    ws.resize(int(box.w) / f.cell, int(box.h) / f.line, f.cell, f.line);
  int out = 0;
  auto draw = [&](const Row &row) {
    float y = box.y + out++ * f.line;
    for (size_t i = 0; i < row.cells.size(); ++i) {
      auto &c = row.cells[i];
      float x = box.x + i * f.cell;
      Tint fg = paint(c.fg, 0xdde4eaff), bg = paint(c.bg, 0x11161bff);
      if (c.attrs & Inverse)
        std::swap(fg, bg);
      if (bg != 0x11161bff)
        scene.rect({x, y, float(f.cell), float(f.line)}, bg);
    }
    for (size_t i = 0; i < row.cells.size(); ++i) {
      auto &c = row.cells[i];
      if (c.wide >= 2)
        continue;
      float x = box.x + i * f.cell;
      Tint fg = (c.attrs & Inverse) ? paint(c.bg, 0x11161bff)
                                    : paint(c.fg, 0xdde4eaff);
      if (c.attrs & Faint)
        fg = (fg & 0xffffff00) | 140;
      float width = f.cell * (c.wide == 1 ? 2 : 1);
      if (!c.grapheme.empty())
        f.text(&scene, x, y, utf8(c), fg, c.attrs & Bold, c.attrs & Italic,
               width);
      if (c.underline)
        scene.rect({x, y + f.ascent + 1, width, 1}, fg);
      if (c.attrs & Strike)
        scene.rect({x, y + f.ascent / 2, width, 1}, fg);
    }
  };
  for (auto &r : ws.history)
    draw(r);
  for (auto &r : t.changed) {
    if (out >= t.rows)
      break;
    draw(r);
  }
  if (!ws.scroll && t.cursor.visible && ws.focus == "terminal") {
    Rect caret{box.x + t.cursor.x * f.cell, box.y + t.cursor.y * f.line,
               float(f.cell), float(f.line)};
    if (t.cursor.style == 0)
      caret.w = 2;
    if (t.cursor.style == 2) {
      caret.y += caret.h - 2;
      caret.h = 2;
    }
    if (t.cursor.style == 3) {
      scene.rect({caret.x, caret.y, caret.w, 1}, 0x91e8c3ff);
      scene.rect({caret.x, caret.y + caret.h - 1, caret.w, 1}, 0x91e8c3ff);
      scene.rect({caret.x, caret.y, 1, caret.h}, 0x91e8c3ff);
      scene.rect({caret.x + caret.w - 1, caret.y, 1, caret.h}, 0x91e8c3ff);
    } else
      scene.rect(caret, t.cursor.style == 1 ? 0x91e8c366 : 0x91e8c3ff);
  }
  scene.pop();
}
void Panes::text(std::string_view value) {
  if (save_prompt) {
    filename += value;
    return;
  }
  if (ws.focus == "terminal") {
    ws.request(TerminalInputBytes{ws.screen.session_id, std::string(value)});
    return;
  }
  auto pos = ws.buffer.cursor_byte_offset;
  ws.edit(pos, pos, std::string(value), pos + value.size());
  follow = true;
}
void Panes::key(const SDL_KeyboardEvent &k) {
  auto code = k.scancode;
  auto ctrl = k.mod & SDL_KMOD_CTRL;
  if (save_prompt) {
    if (code == SDL_SCANCODE_ESCAPE)
      save_prompt = false;
    else if (code == SDL_SCANCODE_BACKSPACE)
      filename.resize(prev(filename, filename.size()));
    else if (code == SDL_SCANCODE_RETURN && !filename.empty()) {
      ws.save(filename);
      save_prompt = false;
    }
    return;
  }
  if (ws.focus == "terminal") {
    auto key = physical_key(code);
    if (!key)
      return;
    bool special = code == SDL_SCANCODE_RETURN ||
                   code == SDL_SCANCODE_KP_ENTER || code == SDL_SCANCODE_TAB ||
                   code == SDL_SCANCODE_ESCAPE ||
                   code == SDL_SCANCODE_BACKSPACE ||
                   (code >= SDL_SCANCODE_F1 && code <= SDL_SCANCODE_UP);
    if (!special && !ctrl && !(k.mod & (SDL_KMOD_ALT | SDL_KMOD_GUI)))
      return;
    uint16_t mods = (ctrl ? GHOSTTY_MODS_CTRL : 0) |
                    (k.mod & SDL_KMOD_SHIFT ? GHOSTTY_MODS_SHIFT : 0) |
                    (k.mod & SDL_KMOD_ALT ? GHOSTTY_MODS_ALT : 0) |
                    (k.mod & SDL_KMOD_GUI ? GHOSTTY_MODS_SUPER : 0);
    std::string unmodified;
    SDL_Keycode symbol = SDL_GetKeyFromScancode(code, SDL_KMOD_NONE, true);
    if (symbol >= 32 && symbol < 127)
      unmodified += static_cast<char>(symbol);
    ws.request(TerminalKeyEvent{ws.screen.session_id, key,
                                uint8_t(k.repeat ? 2 : 1), mods,
                                std::move(unmodified)});
    return;
  }
  auto &b = ws.buffer;
  size_t pos = b.cursor_byte_offset, to = pos;
  if (ctrl && code == SDL_SCANCODE_S) {
    if (b.path.empty()) {
      save_prompt = true;
      filename.clear();
    } else
      ws.save({});
    return;
  }
  switch (code) {
  case SDL_SCANCODE_LEFT:
    to = prev(b.text, pos);
    break;
  case SDL_SCANCODE_RIGHT:
    to = next(b.text, pos);
    break;
  case SDL_SCANCODE_UP:
  case SDL_SCANCODE_DOWN:
    to = vertical(b.text, pos, code == SDL_SCANCODE_DOWN);
    break;
  case SDL_SCANCODE_HOME:
    to = line_start(b.text, pos);
    break;
  case SDL_SCANCODE_END:
    to = line_end(b.text, pos);
    break;
  case SDL_SCANCODE_BACKSPACE:
    if (pos)
      ws.edit(prev(b.text, pos), pos, {}, prev(b.text, pos));
    break;
  case SDL_SCANCODE_DELETE:
    if (pos < b.text.size())
      ws.edit(pos, next(b.text, pos), {}, pos);
    break;
  case SDL_SCANCODE_RETURN:
  case SDL_SCANCODE_KP_ENTER:
    text("\n");
    break;
  case SDL_SCANCODE_TAB:
    text("\t");
    break;
  default:
    return;
  }
  if (to != pos)
    ws.edit(pos, pos, {}, to);
  follow = true;
}
void Panes::wheel(float x, float y, int lines) {
  if (terminal_box.contains(x, y))
    ws.scroll_terminal(lines);
  else if (editor_box.contains(x, y)) {
    int last = std::count(ws.buffer.text.begin(), ws.buffer.text.end(), '\n');
    editor_top = std::clamp(editor_top - lines, 0, last);
    follow = false;
  }
}
} // namespace side2::ui
