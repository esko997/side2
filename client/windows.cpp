#include "client/windows.hpp"
namespace side2::ui {
WindowId Windows::open(WindowOptions opt) {
  DesktopWindow w(*ws);
  w.handle.reset(SDL_CreateWindow(opt.title.c_str(),
                                  std::clamp(opt.width, 360, 8192),
                                  std::clamp(opt.height, 220, 8192),
                                  SDL_WINDOW_VULKAN | SDL_WINDOW_RESIZABLE |
                                      SDL_WINDOW_HIGH_PIXEL_DENSITY));
  if (!w.handle)
    throw std::runtime_error(SDL_GetError());
  auto *raw = w.handle.get();
  SDL_SetWindowMinimumSize(raw, 360, 220);
  if (!SDL_StartTextInput(raw))
    throw std::runtime_error(SDL_GetError());
  auto id = SDL_GetWindowID(raw);
  w.options = std::move(opt);
  auto it = all.emplace(id, std::move(w)).first;
  try {
    if (gfx)
      gfx->add_window(raw);
    else
      gfx = std::make_unique<GfxBackend>(raw);
  } catch (...) {
    all.erase(it);
    throw;
  }
  if (!active)
    active = id;
  return id;
}
void Windows::destroy(WindowId id) {
  gfx->destroy_window(id);
  all.erase(id);
  if (id == active)
    active = all.empty() ? 0 : all.begin()->first;
}
} // namespace side2::ui
