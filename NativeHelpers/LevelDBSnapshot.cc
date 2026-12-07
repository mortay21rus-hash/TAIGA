// Binary transport for private maintenance snapshots; never opens browser keys.
#include <leveldb/db.h>
#include <leveldb/write_batch.h>
#include <cstdint>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>

namespace {
constexpr size_t kMaximumField = 4 * 1024 * 1024;
constexpr size_t kMaximumBytes = 128 * 1024 * 1024;
size_t bytes = 0;

void Count(size_t size) {
  bytes += size + 4;
  if (size > kMaximumField || bytes > kMaximumBytes)
    throw std::runtime_error("Snapshot exceeds the size limit");
}

void Write(std::string_view value) {
  Count(value.size());
  char length[4];
  for (unsigned i = 0; i < 4; ++i) length[i] = static_cast<char>((value.size() >> (8 * i)) & 255);
  std::cout.write(length, 4);
  std::cout.write(value.data(), value.size());
  if (!std::cout.good()) throw std::runtime_error("Snapshot output failed");
}

bool Read(std::string& value, bool allow_end) {
  char length[4];
  std::cin.read(length, 4);
  if (!std::cin && allow_end && std::cin.eof() && std::cin.gcount() == 0) return false;
  if (!std::cin) throw std::runtime_error("Truncated snapshot field");
  uint32_t size = 0;
  for (unsigned i = 0; i < 4; ++i) size |= static_cast<uint32_t>(static_cast<uint8_t>(length[i])) << (8 * i);
  Count(size);
  value.resize(size);
  if (!std::cin.read(value.data(), size)) throw std::runtime_error("Truncated snapshot data");
  return true;
}

void Flush(leveldb::DB& database, leveldb::WriteBatch& batch) {
  leveldb::WriteOptions options;
  options.sync = true;
  if (!database.Write(options, &batch).ok()) throw std::runtime_error("Snapshot write failed");
  batch.Clear();
}
}

int main(int argc, const char* argv[]) {
  if (argc != 3 || (std::string_view(argv[1]) != "read" && std::string_view(argv[1]) != "write")) return 2;
  try {
    const bool write = std::string_view(argv[1]) == "write";
    leveldb::Options options;
    options.paranoid_checks = true;
    options.create_if_missing = write;
    options.error_if_exists = write;
    leveldb::DB* pointer = nullptr;
    if (!leveldb::DB::Open(options, argv[2], &pointer).ok())
      throw std::runtime_error("Cannot open the private snapshot");
    std::unique_ptr<leveldb::DB> database(pointer);
    if (!write) {
      leveldb::ReadOptions read;
      read.verify_checksums = true;
      std::unique_ptr<leveldb::Iterator> cursor(database->NewIterator(read));
      for (cursor->SeekToFirst(); cursor->Valid(); cursor->Next()) {
        Write(cursor->key().ToString()); Write(cursor->value().ToString());
      }
      if (!cursor->status().ok()) throw std::runtime_error("Snapshot checksum failed");
    } else {
      leveldb::WriteBatch batch;
      std::string key, value, previous;
      bool first = true;
      while (Read(key, true)) {
        Read(value, false);
        if (!first && key <= previous) throw std::runtime_error("Snapshot keys are not unique and sorted");
        first = false;
        previous = key;
        batch.Put(key, value);
        if (batch.ApproximateSize() >= 4 * 1024 * 1024) Flush(*database, batch);
      }
      Flush(*database, batch);
    }
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
