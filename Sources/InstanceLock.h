#pragma once
#include <cerrno>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

// Share this persistent inode with update tooling. Never unlink it on release.
class TAInstanceLock {
 int descriptor_=-1;
 public:
 TAInstanceLock()=default;
 TAInstanceLock(const TAInstanceLock&)=delete;
 TAInstanceLock& operator=(const TAInstanceLock&)=delete;
 ~TAInstanceLock(){if(descriptor_>=0)close(descriptor_);}
 int acquire(const char *path) {
  if(descriptor_>=0)return EALREADY;
  int fd=open(path,O_CREAT|O_RDWR|O_NOFOLLOW|O_CLOEXEC,0600);
  if(fd<0)return errno;
  auto failure=[fd](int code){close(fd);return code;};
  struct stat value{};
  if(fstat(fd,&value)!=0)return failure(errno);
  if(!S_ISREG(value.st_mode)||value.st_uid!=getuid()||value.st_nlink!=1)return failure(EACCES);
  if(flock(fd,LOCK_EX|LOCK_NB)!=0)return failure(errno);
  // Re-read under ownership: a preceding updater may have written its marker
  // after the initial stat. Only explicit completed recovery may clear it.
  if(fstat(fd,&value)!=0)return failure(errno);
  if(value.st_size!=0)return failure(EINPROGRESS);
  if(fchmod(fd,0600)!=0)return failure(errno);
  descriptor_=fd;
  return 0;
 }
};
