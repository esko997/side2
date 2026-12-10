#include "daemon/lua_daemon.hpp"
#include <iostream>
#include <lua.hpp>
#include <map>
namespace side2 {
namespace {
void lua_budget_hook(lua_State *l, lua_Debug *) {
  luaL_error(l, "Lua instruction budget exceeded");
}
void push(lua_State *l, const Json &v, int depth = 0) {
  if (depth > 24)
    throw std::runtime_error("Lua value nesting limit");
  if (v.is_null())
    lua_pushnil(l);
  else if (v.is_boolean())
    lua_pushboolean(l, v.get<bool>());
  else if (v.is_number())
    lua_pushnumber(l, v.get<double>());
  else if (v.is_string()) {
    auto &s = v.get_ref<const std::string &>();
    lua_pushlstring(l, s.data(), s.size());
  } else {
    lua_newtable(l);
    int i = 0;
    for (auto it = v.begin(); it != v.end(); ++it) {
      push(l, *it, depth + 1);
      if (v.is_array())
        lua_rawseti(l, -2, ++i);
      else
        lua_setfield(l, -2, it.key().c_str());
    }
  }
}
Json read(lua_State *l, int index, int &budget, int depth = 0) {
  if (index < 0)
    index = lua_gettop(l) + index + 1;
  if (--budget < 0 || depth > 24)
    throw std::runtime_error("Lua value size limit");
  switch (lua_type(l, index)) {
  case LUA_TNIL:
    return nullptr;
  case LUA_TBOOLEAN:
    return bool(lua_toboolean(l, index));
  case LUA_TNUMBER:
    return lua_tonumber(l, index);
  case LUA_TSTRING: {
    size_t len;
    auto text = lua_tolstring(l, index, &len);
    if (len > 8 * 1024 * 1024)
      throw std::runtime_error("Lua string limit");
    return std::string(text, len);
  }
  case LUA_TTABLE: {
    bool array = lua_objlen(l, index) > 0;
    Json out = array ? Json::array() : Json::object();
    if (array) {
      auto n = lua_objlen(l, index);
      for (size_t i = 1; i <= n; ++i) {
        lua_rawgeti(l, index, i);
        out.push_back(read(l, -1, budget, depth + 1));
        lua_pop(l, 1);
      }
    } else {
      lua_pushnil(l);
      while (lua_next(l, index)) {
        if (lua_type(l, -2) != LUA_TSTRING)
          throw std::runtime_error("expected string key");
        out[lua_tostring(l, -2)] = read(l, -1, budget, depth + 1);
        lua_pop(l, 1);
      }
    }
    return out;
  }
  default:
    throw std::runtime_error("unsupported Lua result");
  }
}
} // namespace
struct DaemonLua::Vm {
  lua_State *l = luaL_newstate();
  Access access;
  struct Handler {
    Json spec;
    int ref;
  };
  std::map<std::string, Handler> tools, resources;
  std::map<std::string, std::vector<int>> listeners;
  explicit Vm(Access a) : access(std::move(a)) {
    if (!l)
      throw std::bad_alloc();
    luaL_openlibs(l);
    lua_newtable(l);
    lua_newtable(l);
    bind("register_tool");
    bind("register_resource");
    lua_setfield(l, -2, "mcp");
    bind("on");
    for (auto name :
         {"buffers", "proposals", "diagnostics", "terminals", "prompts"})
      bind(name);
    lua_setglobal(l, "side2");
  }
  ~Vm() { lua_close(l); }
  void bind(const char *name) {
    lua_pushlightuserdata(l, this);
    lua_pushstring(l, name);
    lua_pushcclosure(l, dispatch, 2);
    lua_setfield(l, -2, name);
  }
  static int dispatch(lua_State *l) {
    try {
      auto &v = *static_cast<Vm *>(lua_touserdata(l, lua_upvalueindex(1)));
      std::string_view op = lua_tostring(l, lua_upvalueindex(2));
      int budget = 20000;
      if (op == "on" || op.starts_with("register_")) {
        if (!lua_isfunction(l, 2))
          throw std::runtime_error("expected a handler");
        if (op == "on") {
          auto name = luaL_checkstring(l, 1);
          auto &refs = v.listeners[name];
          if (refs.size() >= 64)
            throw std::runtime_error("event handler limit");
          lua_pushvalue(l, 2);
          refs.push_back(luaL_ref(l, LUA_REGISTRYINDEX));
        } else {
          auto spec = read(l, 1, budget);
          bool res = op == "register_resource";
          auto &registry = res ? v.resources : v.tools;
          auto name = spec.at(res ? "uri" : "name").get<std::string>();
          if (name.empty() || name.size() > 512 || registry.size() >= 256 ||
              registry.contains(name) || (!res && name.starts_with("side2_")))
            throw std::runtime_error(
                "duplicate, reserved or invalid tool/resource");
          if (!res && !spec.contains("inputSchema"))
            spec["inputSchema"] = {{"type", "object"}};
          lua_pushvalue(l, 2);
          registry[name] = {spec, luaL_ref(l, LUA_REGISTRYINDEX)};
        }
        return 0;
      }
      auto arg = lua_gettop(l) ? read(l, 1, budget) : Json(nullptr);
      push(l, v.access(op, arg));
      return 1;
    } catch (const std::exception &e) {
      lua_pushstring(l, e.what());
    }
    return lua_error(l);
  }
  Json invoke(int ref, const Json &args) {
    auto top = lua_gettop(l);
    try {
      lua_rawgeti(l, LUA_REGISTRYINDEX, ref);
      push(l, args);
      lua_sethook(l, lua_budget_hook, LUA_MASKCOUNT, 2000000);
      int rc = lua_pcall(l, 1, 1, 0);
      lua_sethook(l, nullptr, 0, 0);
      if (rc)
        throw std::runtime_error(lua_tostring(l, -1) ? lua_tostring(l, -1)
                                                     : "Lua handler failed");
      int budget = 20000;
      auto result = read(l, -1, budget);
      lua_settop(l, top);
      return result;
    } catch (...) {
      lua_sethook(l, nullptr, 0, 0);
      lua_settop(l, top);
      throw;
    }
  }
};
DaemonLua::DaemonLua(std::string path, Access a)
    : path(std::move(path)), access(std::move(a)), vm(nullptr) {}
DaemonLua::~DaemonLua() = default;
void DaemonLua::reload() {
  auto candidate = std::make_unique<Vm>(access);
  auto l = candidate->l;
  if (luaL_loadfile(l, path.c_str()))
    throw std::runtime_error(lua_tostring(l, -1) ? lua_tostring(l, -1)
                                                 : "failed to load daemon UI");
  lua_sethook(l, lua_budget_hook, LUA_MASKCOUNT, 2000000);
  int rc = lua_pcall(l, 0, 0, 0);
  lua_sethook(l, nullptr, 0, 0);
  if (rc)
    throw std::runtime_error(lua_tostring(l, -1) ? lua_tostring(l, -1)
                                                 : "failed to load daemon UI");
  vm = std::move(candidate);
}
Json DaemonLua::list(bool resources) const {
  auto out = Json::array();
  if (vm)
    for (auto &[name, h] : resources ? vm->resources : vm->tools)
      out.push_back(h.spec);
  return out;
}
Json DaemonLua::call(bool resource, const std::string &name, const Json &args) {
  if (!vm)
    throw std::runtime_error("daemon script unavailable");
  auto &map = resource ? vm->resources : vm->tools;
  if (!map.contains(name))
    throw std::runtime_error("unknown tool or resource");
  return vm->invoke(map.at(name).ref, args);
}
void DaemonLua::event(std::string_view name, const Json &value) {
  if (!vm)
    return;
  auto it = vm->listeners.find(std::string(name));
  if (it == vm->listeners.end())
    return;
  auto refs = it->second;
  for (auto ref : refs)
    try {
      vm->invoke(ref, value);
    } catch (const std::exception &e) {
      std::cerr << "daemon Lua event: " << e.what() << '\n';
    }
}
} // namespace side2
