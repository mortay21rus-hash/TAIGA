#pragma once

#include <algorithm>
#include <optional>
#include <string>
#include <string_view>

namespace TAPrivacy {

inline bool Domain(std::string_view host, std::string_view base) {
 return host == base || (host.size() > base.size() && host.ends_with(base) &&
                         host[host.size() - base.size() - 1] == '.');
}

inline std::string LowerKey(std::string_view raw) {
 auto hex = [](char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
 };
 std::string key;
 for (size_t i = 0; i < raw.size(); ++i) {
  char c = raw[i];
  if (c == '%' && i + 2 < raw.size()) {
   int a = hex(raw[i + 1]), b = hex(raw[i + 2]);
   if (a < 0 || b < 0) return {};
   c = static_cast<char>(16 * a + b);
   i += 2;
  }
  key += (c >= 'A' && c <= 'Z') ? c + ('a' - 'A') : c;
 }
 return key;
}

// Inspect names only. Re-encoding values changes '+', escapes, signed data,
// repeated fields and fragments. Navigation callers supply a canonical host.
inline std::optional<std::string> CleanLink(std::string_view address, std::string_view host) {
 const auto query = address.find('?'), fragment = address.find('#');
 if (query == address.npos || query > fragment || host.empty()) return std::nullopt;
 if (host.ends_with('.')) host.remove_suffix(1);
 if (host == "ya.ru" && address.substr(0, query) ==
     "https://ya.ru/project/browser/error3/index_pp_bro_dencoder") return std::nullopt;
 const bool youtube = Domain(host, "youtube.com") || Domain(host, "youtu.be") ||
                      Domain(host, "youtube-nocookie.com");
 constexpr std::string_view protectedKeys[] = {
  "signature", "sig", "hmac", "hash", "key-pair-id", "policy", "expires",
  "oauth_signature", "samlrequest", "samlresponse", "access_token", "id_token",
  "code", "state", "token", "redirect_uri", "payment_id", "client_secret",
  "x-amz-signature", "x-goog-signature", "x-oss-signature", "x-ms-signature"
 };
 constexpr std::string_view tracking[] = {
  "fbclid", "gclid", "dclid", "yclid", "ysclid", "msclkid", "twclid", "ttclid",
  "gbraid", "wbraid", "srsltid", "igshid", "igsh", "_gl", "_ga", "_hsenc",
  "_hsmi", "mc_cid", "mc_eid", "mkt_tok", "vero_id", "rb_clickid", "li_fat_id",
  "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content",
  "utm_id", "utm_source_platform", "utm_creative_format", "utm_marketing_tactic"
 };
 auto rest = address.substr(query + 1, fragment == address.npos ? fragment : fragment - query - 1);
 std::string result(address.substr(0, query));
 bool changed = false, first = true;
 for (;;) {
  const auto separator = rest.find('&');
  const auto pair = rest.substr(0, separator);
  auto key = LowerKey(pair.substr(0, pair.find('=')));
  if (std::ranges::find(protectedKeys, key) != std::end(protectedKeys)) return std::nullopt;
  if ((youtube && key == "si") || std::ranges::find(tracking, key) != std::end(tracking)) {
   changed = true;
  } else {
   result += first ? '?' : '&';
   result += pair;
   first = false;
  }
  if (separator == rest.npos) break;
  rest.remove_prefix(separator + 1);
 }
 if (!changed) return std::nullopt;
 if (fragment != address.npos) result += address.substr(fragment);
 return result;
}

}  // namespace TAPrivacy
