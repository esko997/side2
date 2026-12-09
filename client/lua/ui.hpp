#pragma once
#include "client/panes.hpp"
struct lua_State;
namespace side2::ui {
class Ui {
  lua_State *L{};
  int module{-1}, state{-1};
  std::string path;
  bool call(int ref, const char *name, int args);

public:
  Panes &panes;
  Scene *scene{};
  Font *font{};
  int reloads{};
  std::string error;
  explicit Ui(Panes &, std::string script);
  ~Ui();
  void reload();
  void draw(Scene &, Font &, int w, int h);
  void focus(std::string name);
};
} // namespace side2::ui
