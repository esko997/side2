#include "client/lua/ui.hpp"
#include <cstdio>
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
  WinConfigure
};
int binding(lua_State *l) {
  // Unwind native exceptions before lua_error transfers control back to pcall.
  try {
    auto &u = ui(l);
    auto &ws = u.panes->ws;
    auto op = Op(lua_tointeger(l, lua_upvalueindex(2)));
    switch (op) {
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
      field("revision", ws.buffer.buffer_rev.value);
      field("cursor", ws.buffer.cursor_byte_offset);
      field("reloads", u.reloads);
      field("line", u.font ? u.font->line : 18);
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
  table(L, this, "window",
        {{"open", WinOpen},
         {"close", WinClose},
         {"list", WinList},
         {"describe", WinDescribe},
         {"set_title", WinTitle},
         {"configure", WinConfigure}});
  table(L, this, "draw",
        {{"rect", RectOp},
         {"text", Text},
         {"measure_text", Measure},
         {"push_clip", PushClip},
         {"pop_clip", PopClip},
         {"terminal", Terminal},
         {"editor", Editor}});
  table(L, this, "state",
        {{"sessions", Sessions},
         {"buffers", Buffers},
         {"terminal", Attach},
         {"buffer", Open},
         {"layout_get", GetLayout},
         {"layout_set", SetLayout},
         {"focus", Focus},
         {"info", Info}});
  lua_setglobal(L, "side2");
  lua_newtable(L);
  state = luaL_ref(L, LUA_REGISTRYINDEX);
  reload();
}
Ui::~Ui() { lua_close(L); }
bool Ui::call(int ref, const char *name, int args) {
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
  if (!lua_pcall(L, args + 1, 0, 0))
    return true;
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
  scene = nullptr;
  font = nullptr;
  s.clips.resize(1);
  if (!error.empty()) {
    s.rect({0, 0, float(w), float(f.line + 10)}, 0x8d2638ff);
    f.text(&s, 8, 5, error, 0xffffffff);
  }
}
} // namespace side2::ui
