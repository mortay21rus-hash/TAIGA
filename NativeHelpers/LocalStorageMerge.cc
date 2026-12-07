#include <leveldb/db.h>
#include <leveldb/write_batch.h>

#include <charconv>
#include <cstdint>
#include <iostream>
#include <limits>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <stdexcept>
#include <string>
#include <string_view>

// This maintenance tool links the pinned LevelDB and Snappy static libraries.
// Its caller supplies three private snapshots, preserving the browser databases.

namespace {
using Database = std::unique_ptr<leveldb::DB>;

Database Open(const char* path) {
  leveldb::Options options;
  options.paranoid_checks = true;
  leveldb::DB* database = nullptr;
  if (!leveldb::DB::Open(options, path, &database).ok())
    throw std::runtime_error("Cannot open the private database snapshot");
  return Database(database);
}

leveldb::ReadOptions ReadOptions() {
  leveldb::ReadOptions options;
  options.verify_checksums = true;
  return options;
}

// Chromium's Local Storage schema 1 groups data and both metadata records by
// the exact serialized StorageKey, including its third-party partition.
std::string StorageKey(std::string_view key) {
  if (key == "VERSION") return {};
  std::string_view result;
  if (key.starts_with("META:")) result = key.substr(5);
  else if (key.starts_with("METAACCESS:")) result = key.substr(11);
  else if (key.starts_with('_')) {
    const auto separator = key.find('\0', 1);
    if (separator == std::string_view::npos)
      throw std::runtime_error("Unsupported Local Storage key");
    result = key.substr(1, separator - 1);
  } else {
    throw std::runtime_error("Unsupported Local Storage key");
  }
  if (result.empty() || result.find('\0') != std::string_view::npos)
    throw std::runtime_error("Invalid Local Storage partition");
  return std::string(result);
}

void RequireVersion(leveldb::DB& database) {
  std::string version;
  if (!database.Get(ReadOptions(), "VERSION", &version).ok() || version != "1")
    throw std::runtime_error("Unsupported Local Storage schema");
}

template <class Operation>
size_t Each(leveldb::DB& database, Operation operation) {
  RequireVersion(database);
  std::unique_ptr<leveldb::Iterator> cursor(database.NewIterator(ReadOptions()));
  size_t rows = 0;
  for (cursor->SeekToFirst(); cursor->Valid(); cursor->Next()) {
    operation(cursor->key(), cursor->value(), StorageKey(cursor->key().ToString()));
    ++rows;
  }
  if (!cursor->status().ok()) throw std::runtime_error("Database snapshot checksum failed");
  return rows;
}

void Flush(leveldb::DB& database, leveldb::WriteBatch& batch) {
  leveldb::WriteOptions options;
  options.sync = true;
  if (!database.Write(options, &batch).ok()) throw std::runtime_error("Database merge write failed");
  batch.Clear();
}

void RequireSame(leveldb::DB& destination, const leveldb::Slice& key, const leveldb::Slice& value) {
  std::string actual;
  if (!destination.Get(ReadOptions(), key, &actual).ok() || actual != value.ToString())
    throw std::runtime_error("Merged database verification failed");
}

using Values = std::map<std::string, std::string>;
using Partitions = std::map<std::string, Values>;

bool Website(std::string_view partition) {
  return partition.starts_with("http://") || partition.starts_with("https://");
}

std::optional<uint64_t> ConsumeVarint(std::string_view& bytes) {
  uint64_t value = 0;
  for (unsigned shift = 0; shift < 64 && !bytes.empty(); shift += 7) {
    const auto byte = static_cast<unsigned char>(bytes.front());
    bytes.remove_prefix(1);
    if (shift == 63 && byte > 1) return std::nullopt;
    value |= uint64_t(byte & 127) << shift;
    if (byte < 128) return value;
  }
  return std::nullopt;
}

// schema 1 LocalStorageAreaWriteMetaData stores a Windows-epoch microsecond
// time and the area's byte count. Read the metadata without copying its values.
std::optional<uint64_t> WriteTime(std::string_view bytes) {
  if (bytes.size() > 64) return std::nullopt;
  std::optional<uint64_t> time, size;
  while (!bytes.empty()) {
    const auto tag = ConsumeVarint(bytes);
    const auto value = ConsumeVarint(bytes);
    if (!tag || !value) return std::nullopt;
    if (*tag == 8) time = value;
    else if (*tag == 16) size = value;
    else return std::nullopt;
  }
  if (!size || !time || *time == 0 || *time > std::numeric_limits<int64_t>::max())
    return std::nullopt;
  return time;
}

enum class DataMatch { kEmptySource, kEqual, kMissing, kDifferent };

DataMatch CompareData(leveldb::DB& source, leveldb::DB& target, const std::string& partition,
                      const leveldb::ReadOptions& options) {
  auto first = std::unique_ptr<leveldb::Iterator>(source.NewIterator(options));
  auto second = std::unique_ptr<leveldb::Iterator>(target.NewIterator(options));
  const std::string prefix = "_" + partition + '\0';
  first->Seek(prefix);
  second->Seek(prefix);
  const auto inside = [&](const leveldb::Iterator& cursor) {
    return cursor.Valid() && cursor.key().starts_with(prefix);
  };
  DataMatch match = DataMatch::kMissing;
  if (!inside(*first)) {
    match = DataMatch::kEmptySource;
  } else if (inside(*second)) {
    while (inside(*first) && inside(*second) && first->key() == second->key() &&
           first->value() == second->value()) {
      first->Next();
      second->Next();
    }
    match = inside(*first) || inside(*second) ? DataMatch::kDifferent : DataMatch::kEqual;
  }
  if (!first->status().ok() || !second->status().ok())
    throw std::runtime_error("Local Storage data comparison failed");
  return match;
}

bool HasMetadata(leveldb::DB& target, const std::string& key, const leveldb::ReadOptions& options) {
  std::string value;
  const auto status = target.Get(options, key, &value);
  if (!status.ok() && !status.IsNotFound())
    throw std::runtime_error("Local Storage target metadata read failed");
  return status.ok();
}

size_t AddPartitions(leveldb::DB& source, leveldb::DB& baseline, const char* path,
                     const std::set<std::string>& selected) {
  auto output = Open(path);
  const size_t baseline_rows = Each(baseline, [](const auto&, const auto&, const auto&) {});
  const size_t prepared_rows = Each(*output, [&](const auto& key, const auto& value, const auto&) {
    RequireSame(baseline, key, value);
  });
  if (prepared_rows != baseline_rows)
    throw std::runtime_error("The private output does not match its baseline");
  size_t added = 0;
  leveldb::WriteBatch batch;
  Each(source, [&](const auto& key, const auto& value, const auto& partition) {
    if (selected.contains(partition)) {
      batch.Put(key, value);
      ++added;
      if (batch.ApproximateSize() >= 4 * 1024 * 1024) Flush(*output, batch);
    }
  });
  Flush(*output, batch);
  Each(source, [&](const auto& key, const auto& value, const auto& partition) {
    if (selected.contains(partition)) RequireSame(*output, key, value);
  });
  Each(baseline, [&](const auto& key, const auto& value, const auto&) {
    RequireSame(*output, key, value);
  });
  if (Each(*output, [](const auto&, const auto&, const auto&) {}) != baseline_rows + added)
    throw std::runtime_error("The added Local Storage row count differs");
  return added;
}

void AuditRecent(leveldb::DB& source, leveldb::DB& target, std::string_view cutoff,
                 const char* destination = nullptr) {
  uint64_t since = 0;
  const auto parsed = std::from_chars(cutoff.data(), cutoff.data() + cutoff.size(), since);
  if (parsed.ec != std::errc() || parsed.ptr != cutoff.data() + cutoff.size() || since == 0 ||
      since > std::numeric_limits<int64_t>::max())
    throw std::runtime_error("Invalid Local Storage time cutoff");
  RequireVersion(source);
  RequireVersion(target);
  auto options = ReadOptions();
  options.fill_cache = false;
  auto cursor = std::unique_ptr<leveldb::Iterator>(source.NewIterator(options));
  size_t matching = 0, missing = 0, different = 0, recent_target = 0;
  size_t invalid = 0, empty = 0, records = 0;
  std::set<std::string> absent;
  for (cursor->Seek("META:"); cursor->Valid() && cursor->key().starts_with("META:"); cursor->Next()) {
    if (++records > 200000)
      throw std::runtime_error("Local Storage metadata exceeds the row limit");
    const std::string partition = StorageKey(cursor->key().ToString());
    if (!Website(partition)) continue;
    const auto time = WriteTime({cursor->value().data(), cursor->value().size()});
    if (!time) {
      ++invalid;
      continue;
    }
    if (*time <= since) continue;
    switch (CompareData(source, target, partition, options)) {
      case DataMatch::kEmptySource: ++empty; break;
      case DataMatch::kEqual: ++matching; break;
      case DataMatch::kMissing:
        ++missing;
        if (!HasMetadata(target, "META:" + partition, options) &&
            !HasMetadata(target, "METAACCESS:" + partition, options))
          absent.insert(partition);
        break;
      case DataMatch::kDifferent: {
        ++different;
        std::string metadata;
        const auto status = target.Get(options, cursor->key(), &metadata);
        if (status.ok() && WriteTime(metadata).value_or(0) > since) ++recent_target;
        else if (!status.ok() && !status.IsNotFound())
          throw std::runtime_error("Local Storage target metadata read failed");
        break;
      }
    }
  }
  if (!cursor->status().ok())
    throw std::runtime_error("Local Storage source metadata read failed");
  if (destination && invalid)
    throw std::runtime_error("The source has unreadable Local Storage write metadata");
  const size_t added = destination ? AddPartitions(source, target, destination, absent) : 0;
  std::cout << "{\"verified\":true,\"sourceRecentPartitions\":" << matching + missing + different
            << ",\"matchingPartitions\":" << matching << ",\"missingTargetPartitions\":" << missing
            << ",\"missingWithTargetMetadata\":" << missing - absent.size()
            << ",\"differentTargetPartitions\":" << different
            << ",\"differentWithRecentTargetWrites\":" << recent_target
            << ",\"emptyRecentSourcePartitions\":" << empty
            << ",\"invalidWriteMetadata\":" << invalid
            << ",\"appliedPartitions\":" << (destination ? absent.size() : 0)
            << ",\"addedRows\":" << added << "}\n";
}

struct Budget {
  size_t bytes = 0;
  void Count(const leveldb::Slice& key, const leveldb::Slice& value) {
    constexpr size_t kMaximumField = 16 * 1024 * 1024;
    constexpr size_t kMaximumCombinedBytes = 256 * 1024 * 1024;
    if (key.size() > kMaximumField || value.size() > kMaximumField ||
        key.size() + value.size() > kMaximumCombinedBytes - bytes)
      throw std::runtime_error("Local Storage comparison exceeds the size limit");
    bytes += key.size() + value.size();
  }
};

Partitions ReadPartitions(leveldb::DB& database, Budget& budget, size_t& rows) {
  Partitions result;
  rows = 0;
  Each(database, [&](const auto& key, const auto& value, const auto& partition) {
    if (++rows > 200000)
      throw std::runtime_error("Local Storage comparison exceeds the row limit");
    budget.Count(key, value);
    if (!partition.empty()) {
      auto& values = result[partition];
      if (key.data()[0] == '_') values.emplace(key.ToString(), value.ToString());
    }
  });
  return result;
}

const Values& Data(const Partitions& partitions, const std::string& key) {
  static const Values empty;
  const auto found = partitions.find(key);
  return found == partitions.end() ? empty : found->second;
}

void ThreeWay(const char* previous_path, const char* source_path,
              const char* baseline_path, const char* destination_path) {
  auto previous = Open(previous_path);
  auto source = Open(source_path);
  auto baseline = Open(baseline_path);
  Budget budget;
  size_t previous_rows, source_rows, baseline_rows;
  const auto old = ReadPartitions(*previous, budget, previous_rows);
  const auto incoming = ReadPartitions(*source, budget, source_rows);
  const auto current = ReadPartitions(*baseline, budget, baseline_rows);
  std::set<std::string> selected;
  size_t new_partitions = 0, conflicts = 0, matching = 0, removed_source = 0;
  for (const auto& [partition, values] : incoming) {
    if (!Website(partition) || values == Data(old, partition)) continue;
    const auto& target = Data(current, partition);
    if (values == target) {
      ++matching;
    } else if (target == Data(old, partition)) {
      selected.insert(partition);
      if (!old.contains(partition)) ++new_partitions;
    } else {
      // This also preserves a deliberate destination deletion. Do not
      // resurrect its old partition just because the source changed again.
      ++conflicts;
    }
  }
  for (const auto& [partition, _] : old) {
    if (Website(partition) && !incoming.contains(partition) && current.contains(partition))
      ++removed_source;
  }

  size_t added = 0, removed = 0;
  if (destination_path) {
    // All input validation and decisions finish before the first write. The
    // caller's output starts as an exact private copy of the baseline.
    auto destination = Open(destination_path);
    const auto output_rows = Each(*destination, [&](const auto& key, const auto& value, const auto&) {
      RequireSame(*baseline, key, value);
    });
    if (output_rows != baseline_rows)
      throw std::runtime_error("The private output does not match its baseline");
    leveldb::WriteBatch batch;
    Each(*baseline, [&](const auto& key, const auto&, const auto& partition) {
      if (selected.contains(partition)) {
        batch.Delete(key);
        ++removed;
        if (batch.ApproximateSize() >= 4 * 1024 * 1024) Flush(*destination, batch);
      }
    });
    Each(*source, [&](const auto& key, const auto& value, const auto& partition) {
      if (selected.contains(partition)) {
        batch.Put(key, value);
        ++added;
        if (batch.ApproximateSize() >= 4 * 1024 * 1024) Flush(*destination, batch);
      }
    });
    Flush(*destination, batch);
    Each(*source, [&](const auto& key, const auto& value, const auto& partition) {
      if (selected.contains(partition)) RequireSame(*destination, key, value);
    });
    Each(*baseline, [&](const auto& key, const auto& value, const auto& partition) {
      if (!selected.contains(partition)) RequireSame(*destination, key, value);
    });
    const auto final_rows = Each(*destination, [](const auto&, const auto&, const auto&) {});
    if (final_rows != baseline_rows - removed + added)
      throw std::runtime_error("The delta result row count differs");
  }
  std::cout << "{\"previousRows\":" << previous_rows << ",\"sourceRows\":" << source_rows
            << ",\"baselineRows\":" << baseline_rows << ",\"selectedPartitions\":" << selected.size()
            << ",\"appliedPartitions\":" << (destination_path ? selected.size() : 0)
            << ",\"newPartitionsApplied\":" << (destination_path ? new_partitions : 0)
            << ",\"newPartitionsSelected\":" << new_partitions
            << ",\"conflictingPartitionsRetained\":" << conflicts
            << ",\"alreadyMatchingPartitions\":" << matching
            << ",\"removedSourcePartitionsRetained\":" << removed_source
            << ",\"replacedRows\":" << removed << ",\"copiedRows\":" << added
            << ",\"auditOnly\":" << (destination_path ? "false" : "true")
            << ",\"verified\":true}\n";
}
}

int main(int argc, const char* argv[]) {
  if (argc < 2) return 2;
  try {
    if (std::string_view(argv[1]) == "--three-way" && argc == 6) {
      ThreeWay(argv[2], argv[3], argv[4], argv[5]);
      return 0;
    }
    if (std::string_view(argv[1]) == "--audit-three-way" && argc == 5) {
      ThreeWay(argv[2], argv[3], argv[4], nullptr);
      return 0;
    }
    if ((std::string_view(argv[1]) == "--audit-recent" && argc == 5) ||
        (std::string_view(argv[1]) == "--add-recent-missing" && argc == 6)) {
      auto source = Open(argv[2]);
      auto target = Open(argv[3]);
      AuditRecent(*source, *target, argv[4], argc == 6 ? argv[5] : nullptr);
      return 0;
    }
    if (argc != 4) return 2;
    if (std::string_view(argv[1]) == "--verify-data") {
      auto source = Open(argv[2]);
      auto destination = Open(argv[3]);
      size_t dataRows = 0;
      Each(*source, [&](const auto& key, const auto& value, const auto&) {
        if (key.size() && key.data()[0] == '_') {
          RequireSame(*destination, key, value);
          ++dataRows;
        }
      });
      Each(*destination, [](const auto&, const auto&, const auto&) {});
      std::cout << "{\"sourceDataRows\":" << dataRows << ",\"verified\":true}\n";
      return 0;
    }
    auto source = Open(argv[1]);
    auto baseline = Open(argv[2]);
    auto destination = Open(argv[3]);
    std::set<std::string> sourcePartitions;
    const size_t sourceRows = Each(*source, [&](const auto&, const auto&, const auto& partition) {
      if (!partition.empty()) sourcePartitions.insert(partition);
    });
    const size_t baselineRows = Each(*baseline, [](const auto&, const auto&, const auto&) {});
    Each(*destination, [&](const auto& key, const auto& value, const auto&) {
      RequireSame(*baseline, key, value);
    });
    leveldb::WriteBatch batch;
    size_t removed = 0;
    Each(*baseline, [&](const auto& key, const auto&, const auto& partition) {
      if (sourcePartitions.contains(partition)) {
        batch.Delete(key);
        ++removed;
        if (batch.ApproximateSize() >= 4 * 1024 * 1024) Flush(*destination, batch);
      }
    });
    Each(*source, [&](const auto& key, const auto& value, const auto&) {
      batch.Put(key, value);
      if (batch.ApproximateSize() >= 4 * 1024 * 1024) Flush(*destination, batch);
    });
    Flush(*destination, batch);
    Each(*source, [&](const auto& key, const auto& value, const auto&) {
      RequireSame(*destination, key, value);
    });
    Each(*baseline, [&](const auto& key, const auto& value, const auto& partition) {
      if (!sourcePartitions.contains(partition)) RequireSame(*destination, key, value);
    });
    const size_t mergedRows = Each(*destination, [](const auto&, const auto&, const auto&) {});
    if (mergedRows != baselineRows - removed + sourceRows - 1)
      throw std::runtime_error("Merged database row count differs");
    std::cout << "{\"sourceRows\":" << sourceRows
              << ",\"sourcePartitions\":" << sourcePartitions.size()
              << ",\"baselineRows\":" << baselineRows << ",\"replacedRows\":" << removed
              << ",\"mergedRows\":" << mergedRows << ",\"verified\":true}\n";
    return 0;
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
