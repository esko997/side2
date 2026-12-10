#pragma once
#include "client/gfx/backend.hpp"
#include "client/panes.hpp"
#include <map>
namespace side2::ui {
using WindowId = SDL_WindowID;
struct WindowOptions {
  std::string title = "SIDE2 · Editor & Terminal", role = "workspace";
  int width = 1080, height = 680;
};
struct DesktopWindow {
  std::unique_ptr<SDL_Window, decltype(&SDL_DestroyWindow)> handle{
      nullptr, SDL_DestroyWindow};
  WindowOptions options;
  Panes panes;
  struct SpaceChord {
    enum class State : uint8_t { Idle, Holding, Nested, Consumed } state{State::Idle};
    uint64_t down_ns{};
    bool swallow_space_text{};
    bool swallow_nested_text{};
    SDL_KeyboardEvent nested_key{};
    std::string nested_text;
  } space_chord;
  bool dirty = true, closing = false, post_click_redraw = false;
  int frames{};
  uint64_t next_frame{};
  std::string shader_error;
  DesktopWindow(Workspace &ws) : panes{ws} {}
};
class Windows {
  Workspace *ws;

public:
  std::map<WindowId, DesktopWindow> all;
  std::unique_ptr<GfxBackend> gfx;
  WindowId active{};
  explicit Windows(Workspace &workspace) : ws(&workspace) {}
  void rebind(Workspace &workspace) {
    ws = &workspace;
    for (auto &[id, w] : all) {
      w.panes.rebind(workspace);
      w.dirty = true;
    }
  }
  WindowId open(WindowOptions);
  void destroy(WindowId);
  void invalidate() {
    for (auto &[id, w] : all)
      w.dirty = true;
  }
};
} // namespace side2::ui
