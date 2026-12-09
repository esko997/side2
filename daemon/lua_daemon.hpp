#pragma once
#include <functional>
#include <memory>
#include <nlohmann/json.hpp>
namespace side2 {
using Json = nlohmann::json;
class DaemonLua {
  struct Vm;
  std::unique_ptr<Vm> vm;
  using Access = std::function<Json(std::string_view, const Json &)>;
  std::string path;
  Access access;

public:
  DaemonLua(std::string, Access);
  ~DaemonLua();
  void reload();
  Json list(bool resources) const;
  Json call(bool resource, const std::string &name, const Json &args);
  void event(std::string_view, const Json &);
};
} // namespace side2
