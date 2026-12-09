#pragma once
#include "client/gfx/font.hpp"
#include <SDL3/SDL.h>
namespace side2::ui {
class GfxBackend {
  struct Impl;
  std::unique_ptr<Impl> impl;

public:
  explicit GfxBackend(SDL_Window *);
  ~GfxBackend();
  void resize();
  bool present(Scene &, Font &);
};
} // namespace side2::ui
