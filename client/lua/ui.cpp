#include "client/lua/ui.hpp"
#include <cstdio>
#include <filesystem>
#include <lua.hpp>
namespace side2::ui {
namespace {
Ui &ui(lua_State *l) {
  return *static_cast<Ui *>(lua_touserdata(l, lua_upvalueindex(1)));
}
float num(lua_State *l, int i) {
  float f = luaL_checknumber(l, i);
  if (!std::isfinite(f) || std::abs(f) > 1e8)
    luaL_error(l, "coordinate out of range");
  return f;
}
Rect rect(lua_State *l, int i) {
  return {num(l, i), num(l, i + 1), num(l, i + 2), num(l, i + 3)};
}
std::string str(lua_State *l, int i) {
  size_t n;
  auto p = luaL_checklstring(l, i, &n);
  return {p, n};
}
void push(lua_State *l, std::string_view s) {
  lua_pushlstring(l, s.data(), s.size());
}
Scene &canvas(lua_State *l) {
  if (!ui(l).scene)
    luaL_error(l, "drawing is only available during draw");
  return *ui(l).scene;
}
enum Op {
  RectOp,
  Text,
  Measure,
  PushClip,
  PopClip,
  Terminal,
  Editor,
  Sessions,
  Buffers,
  Attach,
  Open,
  GetLayout,
  SetLayout,
  Focus,
  Info,
  WinOpen,
  WinClose,
  WinList,
  WinDescribe,
  WinTitle,
  Border,
  Gradient,
  Shadow,
  Disc,
  Line,
  Clip,
  ClipReset,
  ShaderPush,
  ShaderPop,
  Animate,
  ShaderDepth,
  Summary,
  WinConfigure,
  VisibleLines,
  Scrollback,
  Blocks,
  Jump,
  RegularFile,
  SearchOp,
  Propose,
  Proposals,
  Resolve,
  Hover,
  DefinitionOp,
  Complete,
  GetPrompt,
  AnswerPrompt,
  AstMove,
  BufferText,
  Replace,
  Select,
  Undo,
  Redo,
  SaveFile,
  OpenFile
};
void push_row(lua_State *l, const Row &row, uint32_t y) {
  lua_newtable(l);
  lua_pushnumber(l, y);
  lua_setfield(l, -2, "y");
  std::string text;
  lua_newtable(l);
  unsigned end_col = 0;
  for (unsigned col = 0; col < row.cells.size(); ++col) {
    auto &c = row.cells[col];
    if (c.wide >= 2)
      continue;
    auto bytes = c.grapheme.empty() ? " " : cell_text(c);
    for (size_t i = 0; i < bytes.size(); ++i) {
      lua_pushinteger(l, col);
      lua_rawseti(l, -2, text.size() + i + 1);
    }
    text += bytes;
    end_col = col + (c.wide == 1 ? 2 : 1);
  }
  lua_pushinteger(l, end_col);
  lua_rawseti(l, -2, text.size() + 1);
  lua_setfield(l, -2, "columns");
  push(l, text);
  lua_setfield(l, -2, "text");
}
int binding(lua_State *l) {
  // Unwind native exceptions before lua_error transfers control back to pcall.
  try {
    auto &u = ui(l);
    auto &ws = u.panes->ws;
    auto op = Op(lua_tointeger(l, lua_upvalueindex(2)));
    switch (op) {
    case VisibleLines: {
      SessionId id{uint64_t(luaL_checkinteger(l, 1))};
      lua_newtable(l);
      if (id != ws.screen.session_id)
        return 1;
      uint32_t y = 0;
      for (auto *rows : {&ws.history, &ws.screen.changed})
        for (auto &row : *rows) {
          if (y >= ws.screen.rows)
            break;
          push_row(l, row, y);
          lua_rawseti(l, -2, ++y);
        }
      return 1;
    }
    case Scrollback: {
      auto id = SessionId{uint64_t(luaL_checkinteger(l, 1))};
      auto result = std::get<ScrollbackRows>(ws.request(TerminalScrollbackRead{
          id,
          uint32_t(
              std::clamp<lua_Integer>(luaL_checkinteger(l, 2), 0, UINT32_MAX)),
          uint32_t(std::clamp<lua_Integer>(luaL_checkinteger(l, 3), 0, 512))}));
      lua_newtable(l);
      int i = 0;
      for (auto &row : result.rows) {
        push_row(l, row, row.y);
        lua_rawseti(l, -2, ++i);
      }
      lua_pushnumber(l, result.total);
      return 2;
    }
    case Blocks: {
      auto result = std::get<TerminalBlocks>(ws.request(
          TerminalBlocksRead{{uint64_t(luaL_checkinteger(l, 1))},
                             uint32_t(std::clamp<lua_Integer>(
                                 luaL_optinteger(l, 2, 64), 0, 256))}));
      lua_newtable(l);
      int i = 0;
      for (auto &b : result.blocks) {
        lua_newtable(l);
        lua_pushnumber(l, b.start_gen.value);
        lua_setfield(l, -2, "start_gen");
        lua_pushnumber(l, b.end_gen.value);
        lua_setfield(l, -2, "end_gen");
        lua_pushboolean(l, b.complete);
        lua_setfield(l, -2, "complete");
        lua_pushboolean(l, b.has_exit_code);
        lua_setfield(l, -2, "has_exit_code");
        if (b.has_exit_code) {
          lua_pushinteger(l, b.exit_code);
          lua_setfield(l, -2, "exit_code");
        }
        lua_pushinteger(l, b.command_row_hint);
        lua_setfield(l, -2, "command_row_hint");
        lua_rawseti(l, -2, ++i);
      }
      push(l, result.cwd);
      return 2;
    }
    case RegularFile: {
      auto path = str(l, 1);
      std::error_code ec;
      lua_pushboolean(l, path.find('\0') == path.npos &&
                             std::filesystem::is_regular_file(path, ec));
      return 1;
    }
    case SearchOp: {
      static const char *modes[] = {"files",   "grep",     "symbols",
                                    "buffers", "sessions", nullptr};
      WorkspaceSearch req{luaL_optstring(l, 3, "."),
                          SearchMode(luaL_checkoption(l, 1, nullptr, modes)),
                          str(l, 2), 50, bool(lua_toboolean(l, 4))};
      auto result = std::get<WorkspaceSearchResult>(ws.request(req));
      lua_newtable(l);
      int i = 0;
      for (auto &r : result.items) {
        lua_newtable(l);
        auto strfield = [&](const char *key, const std::string &v) {
          push(l, v);
          lua_setfield(l, -2, key);
        };
        auto number = [&](const char *key, double v) {
          lua_pushnumber(l, v);
          lua_setfield(l, -2, key);
        };
        strfield("label", r.label);
        strfield("detail", r.detail);
        strfield("path", r.path);
        number("line", r.line);
        number("col", r.col);
        number("buffer", r.buffer_id.value);
        number("session", r.session_id.value);
        lua_rawseti(l, -2, ++i);
      }
      return 1;
    }
    case Proposals: {
      lua_newtable(l);
      int i = 0;
      for (auto &p : ws.proposals.proposals)
        for (auto &h : p.hunks) {
          lua_newtable(l);
          auto field = [&](const char *s, uint64_t value) {
            lua_pushnumber(l, value);
            lua_setfield(l, -2, s);
          };
          field("id", p.proposal_id);
          field("index", h.index);
          field("start", h.start_byte);
          field("finish", h.end_byte);
          push(l, p.label);
          lua_setfield(l, -2, "label");
          lua_rawseti(l, -2, ++i);
        }
      return 1;
    }
    case Resolve:
      ws.request(BufferResolveHunk{
          ws.buffer.buffer_id, uint64_t(luaL_checkinteger(l, 1)),
          uint32_t(luaL_checkinteger(l, 2)), bool(lua_toboolean(l, 3))});
      return 0;
    case Propose: {
      BufferProposeDiff req{
          ws.buffer.buffer_id, ws.buffer.buffer_rev, str(l, 1), {}};
      luaL_checktype(l, 2, LUA_TTABLE);
      for (int i = 1; i <= int(lua_objlen(l, 2)); ++i) {
        lua_rawgeti(l, 2, i);
        lua_rawgeti(l, -1, 1);
        lua_rawgeti(l, -2, 2);
        lua_rawgeti(l, -3, 3);
        req.hunks.push_back({uint64_t(luaL_checkinteger(l, -3)),
                             uint64_t(luaL_checkinteger(l, -2)), str(l, -1)});
        lua_pop(l, 4);
      }
      auto p = std::get<ProposalCreated>(ws.request(req));
      lua_pushnumber(l, p.proposal_id);
      return 1;
    }
    case Hover:
    case DefinitionOp:
    case Complete: {
      const auto &b = ws.buffer;
      uint32_t line = 1, col = 1;
      for (auto byte :
           std::string_view(b.text).substr(0, b.cursor_byte_offset)) {
        if (byte == '\n') {
          ++line;
          col = 1;
        } else if ((uint8_t(byte) & 192) != 128)
          ++col;
      }
      if (op == Hover) {
        push(l, std::get<LspHoverResult>(
                    ws.request(LspHover{b.buffer_id, line, col}))
                    .markdown);
        return 1;
      }
      if (op == DefinitionOp) {
        auto locs = std::get<LspLocations>(
            ws.request(LspDefinition{b.buffer_id, line, col}));
        if (locs.locations.empty())
          return 0;
        auto &v = locs.locations.front();
        push(l, v.path);
        lua_pushinteger(l, v.line);
        lua_pushinteger(l, v.col);
        return 3;
      }
      auto result = std::get<LspCompletions>(
          ws.request(LspComplete{b.buffer_id, line, col}));
      lua_newtable(l);
      int index = 0;
      for (auto &v : result.items) {
        lua_newtable(l);
        push(l, v.label);
        lua_setfield(l, -2, "label");
        push(l, v.insert_text);
        lua_setfield(l, -2, "text");
        push(l, v.detail);
        lua_setfield(l, -2, "detail");
        lua_rawseti(l, -2, ++index);
      }
      return 1;
    }
    case GetPrompt: {
      if (ws.prompts.empty())
        return 0;
      auto &p = ws.prompts.front();
      lua_newtable(l);
      lua_pushnumber(l, p.prompt_id);
      lua_setfield(l, -2, "id");
      lua_pushnumber(l, p.prompt_epoch);
      lua_setfield(l, -2, "epoch");
      push(l, p.question);
      lua_setfield(l, -2, "question");
      lua_newtable(l);
      int i = 0;
      for (auto &o : p.options) {
        push(l, o);
        lua_rawseti(l, -2, ++i);
      }
      lua_setfield(l, -2, "options");
      return 1;
    }
    case AnswerPrompt: {
      auto id = uint64_t(luaL_checkinteger(l, 1)),
           epoch = uint64_t(luaL_checkinteger(l, 2));
      int choice = luaL_checkinteger(l, 3);
      static uint64_t serial = 0;
      auto req = std::to_string(getpid()) + "-" +
                 std::to_string(SDL_GetPerformanceCounter()) + "-" +
                 std::to_string(++serial);
      auto r = std::get<PromptResult>(
          ws.request(PromptAnswer{id, epoch, req, choice}));
      push(l, r.status);
      return 1;
    }
    case AstMove: {
      static const char *ops[] = {"next_def",     "prev_def",     "parent",
                                  "next_sibling", "prev_sibling", nullptr};
      auto op = AstOp(luaL_checkoption(l, 1, nullptr, ops));
      auto &b = ws.buffer;
      auto p = std::get<BufferOffset>(
          ws.request(BufferAstMove{b.buffer_id, b.cursor_byte_offset, op}));
      if (p.buffer_rev == b.buffer_rev && p.offset != b.cursor_byte_offset)
        ws.edit(0, 0, {}, p.offset);
      u.panes->follow = true;
      return 0;
    }
    case BufferText:
      push(l, ws.buffer.text);
      lua_pushnumber(l, ws.buffer.cursor_byte_offset);
      return 2;
    case Replace: {
      size_t start = luaL_checkinteger(l, 1), end = luaL_checkinteger(l, 2);
      auto value = str(l, 3);
      size_t cursor = luaL_checkinteger(l, 4);
      ws.edit(start, end, std::move(value), cursor);
      u.panes->follow = true;
      return 0;
    }
    case Select:
      u.panes->selection_buffer = ws.buffer.buffer_id;
      u.panes->selection_start = luaL_optinteger(l, 1, 0);
      u.panes->selection_end = luaL_optinteger(l, 2, 0);
      return 0;
    case Undo:
    case Redo: {
      auto &b = ws.buffer;
      try {
        b = std::get<BufferSnapshot>(ws.request(
            op == Redo ? Message(BufferRedo{b.buffer_id, b.buffer_rev})
                       : Message(BufferUndo{b.buffer_id, b.buffer_rev})));
        ws.refresh_buffer = false;
        u.panes->follow = true;
        ws.notice.clear();
      } catch (const Problem &e) {
        if (e.code == ErrorCode::RevisionConflict)
          ws.open(b.buffer_id);
        ws.notice = e.what();
      }
      return 0;
    }
    case SaveFile: {
      auto path = lua_isnoneornil(l, 1) ? std::string() : str(l, 1);
      if (path.empty() && ws.buffer.path.empty()) {
        u.panes->save_prompt = true;
        u.panes->filename.clear();
      } else
        ws.save(path);
      return 0;
    }
    case OpenFile:
      ws.open({}, str(l, 1));
      u.panes->follow = true;
      return 0;
    case Jump: {
      auto path = str(l, 1);
      auto line = std::max<lua_Integer>(1, luaL_checkinteger(l, 2)),
           col = std::max<lua_Integer>(1, luaL_optinteger(l, 3, 1));
      ws.open({}, path);
      auto pos = std::get<BufferOffset>(ws.request(
          BufferPosition{ws.buffer.buffer_id, uint64_t(line), uint64_t(col)}));
      if (pos.buffer_rev != ws.buffer.buffer_rev)
        throw Problem(ErrorCode::RevisionConflict,
                      "buffer changed during jump");
      ws.edit(pos.offset, pos.offset, {}, pos.offset);
      u.panes->follow = true;
      ws.focus = "editor";
      lua_pushnumber(l, ws.buffer.buffer_id.value);
      return 1;
    }
    case WinOpen: {
      WindowOptions o;
      if (lua_istable(l, 1)) {
        lua_getfield(l, 1, "title");
        if (lua_isstring(l, -1))
          o.title = str(l, -1);
        lua_pop(l, 1);
        lua_getfield(l, 1, "role");
        if (lua_isstring(l, -1))
          o.role = str(l, -1);
        lua_pop(l, 1);
        lua_getfield(l, 1, "width");
        o.width = luaL_optinteger(l, -1, o.width);
        lua_pop(l, 1);
        lua_getfield(l, 1, "height");
        o.height = luaL_optinteger(l, -1, o.height);
        lua_pop(l, 1);
      }
      lua_pushinteger(l, u.windows.open(o));
      return 1;
    }
    case WinList: {
      lua_newtable(l);
      int i = 1;
      for (auto &[id, w] : u.windows.all)
        if (!w.closing) {
          lua_pushinteger(l, id);
          lua_rawseti(l, -2, i++);
        }
      return 1;
    }
    case WinClose:
    case WinTitle:
    case WinDescribe:
    case WinConfigure: {
      auto &win = u.windows.all.at(luaL_checkinteger(l, 1));
      auto *h = win.handle.get();
      if (op == WinClose) {
        win.closing = true;
        return 0;
      }
      if (op == WinTitle) {
        auto title = str(l, 2);
        SDL_SetWindowTitle(h, title.c_str());
        return 0;
      }
      if (op == WinConfigure) {
        SDL_SetWindowSize(h, luaL_checkinteger(l, 2), luaL_checkinteger(l, 3));
        win.options.role = str(l, 4);
        return 0;
      }
      int w, hgt;
      SDL_GetWindowSize(h, &w, &hgt);
      lua_newtable(l);
      lua_pushinteger(l, w);
      lua_setfield(l, -2, "width");
      lua_pushinteger(l, hgt);
      lua_setfield(l, -2, "height");
      push(l, SDL_GetWindowTitle(h));
      lua_setfield(l, -2, "title");
      push(l, win.options.role);
      lua_setfield(l, -2, "role");
      return 1;
    }
    case Animate:
      canvas(l).animate = true;
      break;
    case ShaderDepth:
      lua_pushinteger(l, canvas(l).scope);
      return 1;
    case ShaderPop:
      canvas(l).pop_shader();
      break;
    case ShaderPush: {
      auto &c = canvas(l);
      if (c.effects.size() >= 32)
        throw std::runtime_error("maximum 32 shader scopes per window");
      ShaderScope fx;
      fx.path = str(l, 1);
      auto path = std::filesystem::path(fx.path);
      if (path.is_relative() && !std::filesystem::exists(path)) {
        lua_getglobal(l, "SIDE2_UI_DIR");
        path = std::filesystem::path(str(l, -1)).parent_path().parent_path() /
               path;
        lua_pop(l, 1);
      }
      fx.path = std::filesystem::absolute(path).lexically_normal().string();
      auto &term = u.panes->terminal_box;
      auto area = c.clips.back();
      fx.cursor = {term.x + ws.screen.cursor.x * u.font->cell - area.x,
                   term.y + ws.screen.cursor.y * u.font->line - area.y,
                   float(u.font->cell), float(u.font->line)};
      if (lua_istable(l, 2)) {
        for (int i = 0; i < 8; i++) {
          lua_rawgeti(l, 2, i + 1);
          if (lua_isnil(l, -1)) {
            lua_pop(l, 1);
            lua_getfield(l, 2, ("u" + std::to_string(i)).c_str());
          }
          fx.uniforms[i] = luaL_optnumber(l, -1, 0);
          lua_pop(l, 1);
        }
        lua_getfield(l, 2, "cursor");
        if (lua_istable(l, -1)) {
          float *fields[] = {&fx.cursor.x, &fx.cursor.y, &fx.cursor.w,
                             &fx.cursor.h};
          int i = 0;
          for (auto name : {"x", "y", "w", "h"}) {
            lua_getfield(l, -1, name);
            *fields[i++] = luaL_optnumber(l, -1, 0);
            lua_pop(l, 1);
          }
        }
        lua_pop(l, 1);
      }
      c.push_shader(std::move(fx));
      break;
    }
    case Border:
    case Gradient:
    case Shadow:
    case Disc:
    case Line: {
      auto &c = canvas(l);
      Quad q{};
      auto tint = [&](int i) { return Tint(luaL_checknumber(l, i)); };
      if (op == Disc) {
        float x = num(l, 1), y = num(l, 2), r = num(l, 3);
        c.rect({x - r, y - r, 2 * r, 2 * r}, tint(4), r);
        break;
      }
      if (op == Line) {
        float x = num(l, 1), y = num(l, 2), ex = num(l, 3), ey = num(l, 4),
              width = num(l, 5);
        if (width <= 0)
          break;
        float pad = width / 2 + 1;
        q.box = {std::min(x, ex) - pad, std::min(y, ey) - pad,
                 std::abs(x - ex) + 2 * pad, std::abs(y - ey) + 2 * pad};
        q.uv[0] = (x - q.box.x) / q.box.w;
        q.uv[1] = (y - q.box.y) / q.box.h;
        q.uv[2] = (ex - q.box.x) / q.box.w;
        q.uv[3] = (ey - q.box.y) / q.box.h;
        q.width = width;
        q.kind = 5;
        q.color = tint(6);
      } else {
        q.box = rect(l, 1);
        if (op == Border) {
          q.color = tint(5);
          q.radius = num(l, 6);
          q.width = num(l, 7);
          q.secondary = tint(8);
          q.kind = 1;
        }
        if (op == Gradient) {
          q.color = tint(5);
          q.secondary = tint(6);
          q.kind = lua_toboolean(l, 7) ? 3 : 2;
          q.radius = luaL_optnumber(l, 8, 0);
        }
        if (op == Shadow) {
          q.width = std::max(0.5f, num(l, 6));
          q.box.x -= q.width;
          q.box.y -= q.width;
          q.box.w += 2 * q.width;
          q.box.h += 2 * q.width;
          q.radius = num(l, 5) + q.width;
          q.color = tint(7);
          q.kind = 4;
        }
      }
      c.add(q);
      break;
    }
    case Clip: {
      auto &c = canvas(l);
      auto r = c.clips.back();
      for (float v : {r.x, r.y, r.w, r.h})
        lua_pushnumber(l, v);
      lua_pushinteger(l, c.clips.size());
      return 5;
    }
    case ClipReset: {
      auto &c = canvas(l);
      size_t depth = luaL_checkinteger(l, 1);
      if (depth >= 1 && depth <= c.clips.size())
        c.clips.resize(depth);
      break;
    }
    case Summary: {
      auto list = ws.sessions();
      lua_newtable(l);
      int i = 1;
      for (auto &t : list) {
        lua_newtable(l);
        lua_pushnumber(l, t.session_id.value);
        lua_setfield(l, -2, "id");
        lua_pushboolean(l, t.alive);
        lua_setfield(l, -2, "alive");
        lua_pushboolean(l, ws.unread.contains(t.session_id));
        lua_setfield(l, -2, "unread");
        lua_rawseti(l, -2, i++);
      }
      return 1;
    }
    case RectOp:
      canvas(l).rect(rect(l, 1), Tint(luaL_checknumber(l, 5)),
                     luaL_optnumber(l, 6, 0));
      break;
    case Text: {
      auto &c = canvas(l);
      auto x = num(l, 1), y = num(l, 2);
      u.font->text(&c, x, y, str(l, 3), Tint(luaL_checknumber(l, 4)));
      break;
    }
    case Measure: {
      canvas(l);
      lua_pushnumber(l, u.font->text(nullptr, 0, 0, str(l, 1), 0));
      lua_pushnumber(l, u.font->line);
      return 2;
    }
    case PushClip:
      canvas(l).push(rect(l, 1));
      break;
    case PopClip:
      canvas(l).pop();
      break;
    case Terminal:
    case Editor: {
      auto &c = canvas(l);
      auto id = uint64_t(luaL_checknumber(l, 1));
      auto r = rect(l, 2);
      if (op == Terminal && id == ws.screen.session_id.value)
        u.panes->terminal(c, *u.font, r);
      if (op == Editor && id == ws.buffer.buffer_id.value)
        u.panes->editor(c, *u.font, r);
      break;
    }
    case Sessions:
    case Buffers: {
      lua_newtable(l);
      int i = 1;
      if (op == Sessions) {
        auto list = std::get<TerminalListing>(ws.request(TerminalList{}));
        for (auto &t : list.terminals) {
          lua_pushnumber(l, t.session_id.value);
          lua_rawseti(l, -2, i++);
        }
      } else {
        auto list = std::get<BufferListing>(ws.request(BufferList{}));
        for (auto &b : list.buffers) {
          lua_pushnumber(l, b.buffer_id.value);
          lua_rawseti(l, -2, i++);
        }
      }
      return 1;
    }
    case Attach:
      ws.terminal({uint64_t(luaL_optnumber(l, 1, 0))});
      lua_pushnumber(l, ws.screen.session_id.value);
      return 1;
    case Open:
      if (lua_type(l, 1) == LUA_TSTRING)
        ws.open({}, str(l, 1));
      else
        ws.open({uint64_t(luaL_optnumber(l, 1, 0))});
      lua_pushnumber(l, ws.buffer.buffer_id.value);
      return 1;
    case GetLayout:
      ws.layout = std::get<LayoutSnapshot>(ws.request(LayoutGet{}));
      push(l, ws.layout.blob);
      return 1;
    case SetLayout:
      ws.layout = std::get<LayoutSnapshot>(ws.request(LayoutSet{str(l, 1)}));
      break;
    case Focus:
      if (lua_gettop(l)) {
        auto focus = str(l, 1);
        if (focus != "editor" && focus != "terminal")
          throw std::runtime_error("unknown focus");
        ws.focus = focus;
      }
      push(l, ws.focus);
      return 1;
    case Info: {
      lua_newtable(l);
      auto field = [&](const char *name, double value) {
        lua_pushnumber(l, value);
        lua_setfield(l, -2, name);
      };
      field("annotations", ws.annotations.items.size());
      field("diagnostics", ws.diagnostics.items.size());
      field("revision", ws.buffer.buffer_rev.value);
      field("cursor", ws.buffer.cursor_byte_offset);
      field("reloads", u.reloads);
      field("generation", ws.screen.generation.value);
      field("scroll", ws.scroll);
      field("session", ws.screen.session_id.value);
      field("buffer", ws.buffer.buffer_id.value);
      field("cell", u.font ? u.font->cell : 8);
      field("line", u.font ? u.font->line : 18);
      lua_pushboolean(l, u.panes->save_prompt);
      lua_setfield(l, -2, "save_prompt");
      push(l, ws.buffer.path);
      lua_setfield(l, -2, "path");
      push(l, ws.focus);
      lua_setfield(l, -2, "focus");
      lua_pushboolean(l, ws.buffer.dirty);
      lua_setfield(l, -2, "dirty");
      push(l,
           u.panes->save_prompt ? "Save as  " + u.panes->filename : ws.notice);
      lua_setfield(l, -2, "notice");
      return 1;
    }
    }
    return 0;
  } catch (const std::exception &e) {
    lua_pushstring(l, e.what());
  }
  return lua_error(l);
}
void table(lua_State *l, Ui *u, const char *name,
           std::initializer_list<std::pair<const char *, Op>> ops) {
  lua_newtable(l);
  for (auto [key, op] : ops) {
    lua_pushlightuserdata(l, u);
    lua_pushinteger(l, op);
    lua_pushcclosure(l, binding, 2);
    lua_setfield(l, -2, key);
  }
  lua_setfield(l, -2, name);
}
} // namespace
Ui::Ui(Panes &p, Windows &win, std::string script)
    : path(std::move(script)), panes(&p), windows(win) {
  L = luaL_newstate();
  if (!L)
    throw std::runtime_error("Lua allocation failed");
  luaL_openlibs(L);
  lua_newtable(L);
  table(L, this, "terminal",
        {{"visible_lines", VisibleLines},
         {"scrollback", Scrollback},
         {"blocks", Blocks}});
  table(L, this, "editor",
        {{"jump", Jump},
         {"is_file", RegularFile},
         {"proposals", Proposals},
         {"resolve_hunk", Resolve},
         {"propose", Propose},
         {"hover", Hover},
         {"definition", DefinitionOp},
         {"complete", Complete},
         {"ast_move", AstMove},
         {"snapshot", BufferText},
         {"replace", Replace},
         {"select", Select},
         {"undo", Undo},
         {"redo", Redo},
         {"open", OpenFile},
         {"save", SaveFile}});
  table(L, this, "window",
        {{"open", WinOpen},
         {"close", WinClose},
         {"list", WinList},
         {"describe", WinDescribe},
         {"set_title", WinTitle},
         {"configure", WinConfigure}});
  table(L, this, "draw",
        {{"rect", RectOp},
         {"push_shader", ShaderPush},
         {"pop_shader", ShaderPop},
         {"shader_scope", ShaderDepth},
         {"request_animation_frame", Animate},
         {"border", Border},
         {"gradient", Gradient},
         {"shadow", Shadow},
         {"circle", Disc},
         {"line", Line},
         {"clip", Clip},
         {"restore_clip", ClipReset},
         {"text", Text},
         {"measure_text", Measure},
         {"push_clip", PushClip},
         {"pop_clip", PopClip},
         {"terminal", Terminal},
         {"editor", Editor}});
  table(L, this, "state",
        {{"sessions", Sessions},
         {"summaries", Summary},
         {"buffers", Buffers},
         {"terminal", Attach},
         {"buffer", Open},
         {"layout_get", GetLayout},
         {"layout_set", SetLayout},
         {"focus", Focus},
         {"prompt", GetPrompt},
         {"answer", AnswerPrompt},
         {"search", SearchOp},
         {"info", Info}});
  lua_setglobal(L, "side2");
  namespace fs = std::filesystem;
  auto assets = fs::path(path).parent_path();
  if (!fs::exists(assets / "runtime.lua"))
    assets = "lua/ui";
  if (!fs::exists(assets / "runtime.lua"))
    assets = fs::read_symlink("/proc/self/exe").parent_path() / "lua/ui";
  push(L, fs::absolute(assets).string());
  lua_setglobal(L, "SIDE2_UI_DIR");
  if (luaL_dofile(L, (assets / "runtime.lua").c_str())) {
    std::string msg = lua_tostring(L, -1);
    lua_close(L);
    throw std::runtime_error(msg);
  }
  lua_newtable(L);
  state = luaL_ref(L, LUA_REGISTRYINDEX);
  reload();
}
Ui::~Ui() { lua_close(L); }
bool Ui::call(int ref, const char *name, int args, bool *handled) {
  int base = lua_gettop(L) - args;
  lua_rawgeti(L, LUA_REGISTRYINDEX, ref);
  lua_getfield(L, -1, name);
  lua_remove(L, -2);
  if (lua_isnil(L, -1)) {
    lua_settop(L, base);
    return true;
  }
  lua_insert(L, base + 1);
  lua_rawgeti(L, LUA_REGISTRYINDEX, state);
  lua_insert(L, base + 2);
  if (!lua_pcall(L, args + 1, handled ? 1 : 0, 0)) {
    if (handled) {
      *handled = lua_toboolean(L, -1);
      lua_pop(L, 1);
    }
    return true;
  }
  error = lua_tostring(L, -1) ? lua_tostring(L, -1) : "Lua callback failed";
  lua_settop(L, base);
  std::fprintf(stderr, "Lua: %s\n", error.c_str());
  return false;
}
void Ui::reload() {
  if (luaL_loadfile(L, path.c_str()) || lua_pcall(L, 0, 1, 0)) {
    error = lua_tostring(L, -1) ? lua_tostring(L, -1) : "Lua load failed";
    lua_pop(L, 1);
    std::fprintf(stderr, "Lua: %s\n", error.c_str());
    return;
  }
  if (!lua_istable(L, -1)) {
    lua_pop(L, 1);
    error = "UI script must return a module";
    return;
  }
  lua_getfield(L, -1, "draw");
  bool valid = lua_isfunction(L, -1);
  lua_pop(L, 1);
  if (!valid) {
    lua_pop(L, 1);
    error = "UI module needs draw(state, width, height)";
    return;
  }
  lua_getglobal(L, "side2_wrap");
  lua_insert(L, -2);
  if (lua_pcall(L, 1, 1, 0)) {
    error = lua_tostring(L, -1);
    lua_pop(L, 1);
    return;
  }
  int candidate = luaL_ref(L, LUA_REGISTRYINDEX);
  if (!call(candidate, module == -1 ? "init" : "on_reload", 0)) {
    luaL_unref(L, LUA_REGISTRYINDEX, candidate);
    return;
  }
  if (module != -1) {
    ++reloads;
    luaL_unref(L, LUA_REGISTRYINDEX, module);
  }
  module = candidate;
  error.clear();
}
bool Ui::event(const char *kind, float x, float y, float delta, const char *key,
               SDL_Keymod mods) {
  if (module == -1)
    return false;
  lua_newtable(L);
  push(L, kind);
  lua_setfield(L, -2, "kind");
  push(L, key);
  lua_setfield(L, -2, "key");
  lua_pushnumber(L, x);
  lua_setfield(L, -2, "x");
  lua_pushnumber(L, y);
  lua_setfield(L, -2, "y");
  lua_pushnumber(L, delta);
  lua_setfield(L, -2, "delta");
  lua_pushinteger(L, current);
  lua_setfield(L, -2, "window");
  lua_pushboolean(L, mods & SDL_KMOD_CTRL);
  lua_setfield(L, -2, "ctrl");
  lua_pushboolean(L, mods & SDL_KMOD_SHIFT);
  lua_setfield(L, -2, "shift");
  bool handled = false;
  call(module, "on_event", 1, &handled);
  return handled;
}
void Ui::notify(const char *name) {
  if (module != -1)
    call(module, name, 0);
}
void Ui::focus(std::string name) {
  if (module == -1)
    return;
  push(L, name);
  call(module, "on_focus", 1);
}
void Ui::draw(Scene &s, Font &f, int w, int h) {
  scene = &s;
  font = &f;
  panes->editor_box = panes->terminal_box = {};
  if (module != -1) {
    lua_pushnumber(L, w);
    lua_pushnumber(L, h);
    lua_pushinteger(L, current);
    call(module, "draw", 3);
  }
  while (s.scope >= 0)
    s.pop_shader();
  s.epoch = reloads;
  scene = nullptr;
  font = nullptr;
  s.clips.resize(1);
  if (!error.empty()) {
    s.rect({0, 0, float(w), float(f.line + 10)}, 0x8d2638ff);
    f.text(&s, 8, 5, error, 0xffffffff);
  }
}
} // namespace side2::ui
