#pragma once
#include "client/windows.hpp"
struct lua_State;
namespace side2::ui {
class Ui {
  lua_State *L{};
  int module{-1}, state{-1};
  std::string path;
  bool call(int ref, const char *name, int args, bool *handled = nullptr);

public:
  Panes *panes;
  Windows &windows;
  WindowId current{};
  Scene *scene{};
  Font *font{};
  int reloads{};
  std::string error;
  explicit Ui(Panes &, Windows &, std::string script);
  ~Ui();
  void reload();
  bool event(const char *kind, float x, float y, float delta = 0,
             const char *key = "", SDL_Keymod mods = SDL_KMOD_NONE);
  void notify(const char *name);
  void draw(Scene &, Font &, int w, int h);
  void focus(std::string name);
};
} // namespace side2::ui
