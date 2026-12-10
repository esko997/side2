#pragma once
#include <string>
namespace side2 {
// Materializes bundled default lua/ and shaders/ into XDG_CACHE_HOME once
// when running a standalone side2d binary outside a source checkout.
std::string materialize_embedded_assets();
} // namespace side2
