// Synthetic database writer used only by maintenance-tool tests.
#include <leveldb/db.h>
#include <leveldb/write_batch.h>
#include <memory>

int main(int argc, const char* argv[]) {
  if (argc < 2 || argc % 2 != 0) return 2;
  leveldb::Options options;
  options.create_if_missing = true;
  leveldb::DB* pointer = nullptr;
  if (!leveldb::DB::Open(options, argv[1], &pointer).ok()) return 1;
  std::unique_ptr<leveldb::DB> database(pointer);
  leveldb::WriteBatch batch;
  for (int index = 2; index < argc; index += 2) batch.Put(argv[index], argv[index + 1]);
  leveldb::WriteOptions write;
  write.sync = true;
  return database->Write(write, &batch).ok() ? 0 : 1;
}
