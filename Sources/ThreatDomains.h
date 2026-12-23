#pragma once

#include <algorithm>
#include <charconv>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace TAThreat {

constexpr int maximumBytes = 8 * 1024 * 1024;

class Domains {
 public:
  static std::optional<Domains> Parse(std::string_view source, bool trackers = false) {
   const std::string_view title = trackers ? "# Title: HaGeZi's Multi LIGHT - basic protection" : "# Title: HaGeZi's Threat Intelligence Feeds - mini version";
   constexpr std::string_view countPrefix = "# Number of entries: ";
   if (source.size() > maximumBytes || !source.starts_with(title) || !source.ends_with('\n'))
    return std::nullopt;

   Domains result;
   size_t expected = 0;
   while (!source.empty()) {
    const size_t end = source.find('\n');
    auto line = source.substr(0, end);
    source.remove_prefix(end + 1);
    if (line.ends_with('\r')) line.remove_suffix(1);
    if (line.starts_with(countPrefix)) {
     line.remove_prefix(countPrefix.size());
     if (expected || line.empty()) return std::nullopt;
     const auto count = std::from_chars(line.data(), line.data() + line.size(), expected);
     if (count.ec != std::errc{} || count.ptr != line.data() + line.size() ||
         expected == 0 || expected > source.size() / 4) return std::nullopt;
     result.hosts_.reserve(expected);
    } else if (!line.empty() && !line.starts_with('#')) {
     if (result.hosts_.size() >= expected || !IsDomain(line)) return std::nullopt;
     result.hosts_.emplace_back(line);
    }
   }
   if (!expected || result.hosts_.size() != expected) return std::nullopt;
   std::sort(result.hosts_.begin(), result.hosts_.end());
   if (std::adjacent_find(result.hosts_.begin(), result.hosts_.end()) != result.hosts_.end())
    return std::nullopt;
   return result;
  }

  int Count() const { return static_cast<int>(hosts_.size()); }

  // CEF supplies the ASCII, lowercase host. Each comparison starts at a
  // label boundary, so a listed domain covers its subdomains only.
  bool Contains(std::string_view canonicalHost) const {
   if (canonicalHost.ends_with('.')) canonicalHost.remove_suffix(1);
   for (auto dot = canonicalHost.find('.'); dot != std::string_view::npos; dot = canonicalHost.find('.')) {
    if (std::binary_search(hosts_.begin(), hosts_.end(), canonicalHost,
                           [](std::string_view left, std::string_view right) { return left < right; }))
     return true;
    canonicalHost.remove_prefix(dot + 1);
   }
   return false;
  }

 private:
  static bool IsDomain(std::string_view host) {
   if (host.size() > 253 || host.find('.') == std::string_view::npos) return false;
   while (!host.empty()) {
    const auto dot = host.find('.');
    const auto label = host.substr(0, dot);
    if (label.empty() || label.size() > 63 || label.starts_with('-') || label.ends_with('-'))
     return false;
    if (!std::all_of(label.begin(), label.end(), [](char c) {
     return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-';
    })) return false;
    if (dot == std::string_view::npos)
     return std::any_of(label.begin(), label.end(), [](char c) { return c >= 'a' && c <= 'z'; });
    host.remove_prefix(dot + 1);
   }
   return false;
  }

  std::vector<std::string> hosts_;
};

}  // namespace TAThreat
