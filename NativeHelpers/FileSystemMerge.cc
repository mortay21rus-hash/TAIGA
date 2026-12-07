// Operates only on private Origins database snapshots supplied by the caller.
#include <leveldb/db.h>
#include <leveldb/write_batch.h>

#include <algorithm>
#include <charconv>
#include <iomanip>
#include <iostream>
#include <limits>
#include <map>
#include <memory>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

namespace {
using Database = std::unique_ptr<leveldb::DB>;
struct Origins {
  std::map<std::string, std::string> paths;
  int last = -1;
  bool operator==(const Origins&) const = default;
};

int Number(std::string_view value) {
  int result = 0;
  const auto parsed = std::from_chars(value.data(), value.data() + value.size(), result);
  if (parsed.ec != std::errc() || parsed.ptr != value.data() + value.size() || result < -1 ||
      result >= std::numeric_limits<int>::max())
    throw std::runtime_error("Invalid File System directory number");
  return result;
}

std::string Directory(int value) {
  if (value < 0) return "-1";
  std::ostringstream output;
  output << std::setfill('0') << std::setw(3) << value;
  return output.str();
}

Database Open(const char* path, bool create) {
  leveldb::Options options;
  options.paranoid_checks = true;
  options.create_if_missing = create;
  leveldb::DB* pointer = nullptr;
  if (!leveldb::DB::Open(options, path, &pointer).ok())
    throw std::runtime_error("Cannot open the private File System origin map");
  return Database(pointer);
}

Origins Read(leveldb::DB& database) {
  Origins result;
  bool hasLast = false;
  int maximum = -1;
  std::set<std::string> directories;
  leveldb::ReadOptions options;
  options.verify_checksums = true;
  std::unique_ptr<leveldb::Iterator> cursor(database.NewIterator(options));
  for (cursor->SeekToFirst(); cursor->Valid(); cursor->Next()) {
    const auto key = cursor->key().ToString();
    const auto value = cursor->value().ToString();
    if (key == "LAST_PATH") {
      hasLast = true;
      result.last = Number(value);
    } else if (key.starts_with("ORIGIN:") && key.size() > 7 && key.size() <= 65536 &&
               key.find('\0') == std::string::npos) {
      const int number = Number(value);
      if (number < 0 || value != Directory(number) || !directories.insert(value).second)
        throw std::runtime_error("Invalid File System origin path");
      result.paths.emplace(key, value);
      maximum = std::max(maximum, number);
      if (result.paths.size() > 100000)
        throw std::runtime_error("File System origin map exceeds the size limit");
    } else {
      throw std::runtime_error("Unsupported File System origin map");
    }
  }
  if (!cursor->status().ok() || (!hasLast && !result.paths.empty()) || maximum > result.last)
    throw std::runtime_error("Damaged File System origin map");
  return result;
}
}

int main(int argc, const char* argv[]) {
  if (argc != 5) return 2;
  try {
    auto source = Open(argv[1], false);
    auto baseline = Open(argv[2], true);
    auto merged = Open(argv[3], true);
    const auto incoming = Read(*source);
    const auto previous = Read(*baseline);
    if (Read(*merged) != previous)
      throw std::runtime_error("Prepared File System map differs from its baseline");
    auto expected = previous;
    expected.last = std::max(previous.last, Number(argv[4]));
    leveldb::WriteBatch batch;
    std::vector<std::pair<std::string, std::string>> moves;
    for (const auto& [key, directory] : incoming.paths) {
      auto found = expected.paths.find(key);
      if (found == expected.paths.end()) {
        if (expected.last >= std::numeric_limits<int>::max() - 2)
          throw std::runtime_error("File System directory numbers exhausted");
        found = expected.paths.emplace(key, Directory(++expected.last)).first;
      }
      batch.Put(key, found->second);
      moves.emplace_back(directory, found->second);
    }
    batch.Put("LAST_PATH", Directory(expected.last));
    leveldb::WriteOptions options;
    options.sync = true;
    if (!merged->Write(options, &batch).ok() || Read(*merged) != expected)
      throw std::runtime_error("Merged File System origin map failed verification");
    std::cout << "{\"verified\":true,\"sourceOrigins\":" << incoming.paths.size()
              << ",\"baselineOrigins\":" << previous.paths.size()
              << ",\"newOrigins\":" << expected.paths.size() - previous.paths.size()
              << ",\"moves\":[";
    bool first = true;
    for (const auto& [sourcePath, destinationPath] : moves) {
      if (!first) std::cout << ',';
      first = false;
      // Directory values have been restricted to canonical decimal numbers.
      std::cout << "[\"" << sourcePath << "\",\"" << destinationPath << "\"]";
    }
    std::cout << "]}\n";
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
