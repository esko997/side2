#pragma once
#include "client/gfx/font.hpp"
#include "client/workspace.hpp"
#include <SDL3/SDL.h>
namespace side2::ui {
std::string cell_text(const Cell &);
struct Panes {
  Workspace &ws;
  Rect editor_box, terminal_box;
  int editor_top{}, editor_left{};
  BufferHighlights highlights;
  int highlight_top{-1}, highlight_count{};
  bool drives_size = true;
  bool follow = true, save_prompt{};
  std::string filename;
  BufferId selection_buffer{};
  size_t selection_start{}, selection_end{};
  // A navigation request can land between two draws of the modal keymap.
  // Only retain a previous buffer's selection when navigating to it explicitly.
  BufferId last_drawn_buffer{};
  bool navigated{};
  void editor(Scene &, Font &, Rect);
  void terminal(Scene &, Font &, Rect);
  void text(std::string_view);
  void key(const SDL_KeyboardEvent &);
  void wheel(float x, float y, int lines);
};
} // namespace side2::ui
