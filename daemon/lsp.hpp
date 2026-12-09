#pragma once
#include "daemon/store.hpp"
#include <functional>
#include <memory>
namespace side2 {
class Lsp {
  struct Impl;
  std::unique_ptr<Impl> impl;

public:
  using Reply = std::function<void(Message)>;
  using Publish = std::function<void(const BufferDiagnostics &)>;
  Lsp(Store &, int epoll_fd, std::map<std::string, std::string> commands,
      Publish);
  ~Lsp();
  void sync(BufferId, bool save = false);
  void close(BufferId);
  BufferDiagnostics diagnostics(BufferId) const;
  bool request(const Message &, Reply);
  bool event(int fd, uint32_t flags);
  void reaped(pid_t);
  int timeout() const;
  void tick();
};
} // namespace side2
