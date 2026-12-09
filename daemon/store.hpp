#pragma once
#include "shared/io.hpp"
#include <map>

namespace side2 {
class Store {
  std::string dir;
  Fd lock;
  std::map<BufferId, BufferSnapshot> buffers;
  uint64_t next_id{1};
  LayoutSnapshot layout_;
  void append(const Message &);
  void recover(int journal_fd);
  void compact();

public:
  explicit Store(std::string directory);
  const BufferSnapshot &open_buffer(const std::string &path);
  const BufferSnapshot &get(BufferId) const;
  std::vector<BufferSummary> list() const;
  BufferEditResult edit(const BufferEdit &);
  const BufferSnapshot &save(const BufferSave &);
  void close_buffer(BufferId);
  const LayoutSnapshot &layout() const { return layout_; }
  void layout_set(const std::string &);
};
} // namespace side2
