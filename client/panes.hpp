#pragma once
#include "client/gfx/font.hpp"
#include "client/workspace.hpp"
#include <SDL3/SDL.h>
namespace side2::ui {
std::string cell_text(const Cell &);
struct MountedView {
  PaneKind kind{PaneKind::Terminal};
  SessionId session_id;
  BufferId buffer_id;
  Rect box;
  float gutter{}; // editor line-number gutter width inside `box`
};
struct Panes {
  Workspace *ws_ptr;
  explicit Panes(Workspace &w) : ws_ptr(&w) {}
  Workspace &ws() { return *ws_ptr; }
  const Workspace &ws() const { return *ws_ptr; }
  void rebind(Workspace &w) {
    ws_ptr = &w;
    mounted.clear();
    editor_box = terminal_box = {};
    highlight_cache.clear();
    selection_buffer = {};
    selection_start = selection_end = 0;
    dragging_editor = dragging_terminal = false;
    term_sel_valid = false;
    last_drawn_buffer = {};
    navigated = false;
  }
  Rect editor_box, terminal_box;
  // Editor line-number gutter: shared by every window, toggled from Lua via
  // side2.editor.line_numbers(bool) / `:set number` / `:ln`.
  static inline bool line_numbers = true;
  float editor_gutter{};
  std::vector<MountedView> mounted;
  int editor_top{}, editor_left{};
  struct CachedHighlights {
    BufferHighlights data;
    int top{-1}, count{};
  };
  std::map<BufferId, CachedHighlights> highlight_cache;
  bool drives_size = true;
  bool follow = true, save_prompt{};
  std::string filename;
  BufferId selection_buffer{};
  size_t selection_start{}, selection_end{};
  size_t drag_anchor{};
  bool dragging_editor{}, dragging_terminal{};
  SessionId term_sel_session{};
  int term_sel_ax{}, term_sel_ay{}, term_sel_bx{}, term_sel_by{};
  bool term_sel_valid{};
  // A navigation request can land between two draws of the modal keymap.
  // Only retain a previous buffer's selection when navigating to it explicitly.
  BufferId last_drawn_buffer{};
  bool navigated{};
  BufferId line_idx_buffer{};
  BufferRev line_idx_rev{};
  std::vector<size_t> line_starts;
  void ensure_line_index(const BufferSnapshot &);
  void editor(Scene &, Font &, Rect, BufferId id = {});
  void terminal(Scene &, Font &, Rect, SessionId id = {});
  bool pointer_down(float x, float y, int clicks, Font &);
  bool pointer_move(float x, float y, Font &);
  void pointer_up();
  bool copy_selection();
  bool cut_selection();
  bool select_all();
  bool paste_clipboard();
  void text(std::string_view);
  void key(const SDL_KeyboardEvent &);
  void wheel(float x, float y, int lines);
};
} // namespace side2::ui
