#pragma once
#include "shared/protocol.hpp"
#include <functional>
#include <map>
#include <memory>
#include <nlohmann/json.hpp>
namespace side2 {
using Json = nlohmann::json;
class DaemonLua {
  struct Vm;
  std::unique_ptr<Vm> vm;
  static thread_local Vm *active;
  using Access = std::function<Json(std::string_view, const Json &)>;
  std::string path;
  Access access;

public:
  DaemonLua(std::string, Access);
  ~DaemonLua();
  void reload();
  using NodeColors = std::map<std::string, HighlightKind, std::less<>>;
  static const NodeColors *syntax_nodes(const std::string &extension);
  static void color_text(const std::string &extension, std::string_view text,
                         uint32_t offset, std::vector<HighlightSpan> &out);
  Json list(bool resources) const;
  Json call(bool resource, const std::string &name, const Json &args);
  void event(std::string_view, const Json &);
};
} // namespace side2
