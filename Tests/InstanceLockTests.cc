#include "../Sources/InstanceLock.h"
#include <cstdlib>
#include <cstdio>
#include <filesystem>
#include <signal.h>
#include <sys/wait.h>
#include <vector>

static std::vector<pid_t> children;

static void Check(bool value,const char *name) {
 if(!value){
  for(auto child:children)if(waitpid(child,nullptr,WNOHANG)==0){kill(child,SIGKILL);waitpid(child,nullptr,0);}
  std::fprintf(stderr,"FAIL %s\n",name);std::exit(1);
 }
 std::printf("PASS %s\n",name);
}
static bool Busy(int code){return code==EWOULDBLOCK||code==EAGAIN;}

int main() {
 char root[]="/tmp/taiga-instance-lock-XXXXXX";
 Check(mkdtemp(root)!=nullptr,"private instance-lock fixture created");
 auto path=std::filesystem::path(root)/".instance.lock";
 auto other=std::filesystem::path(root)/"development.lock";
 {
  TAInstanceLock first,second,independent;
  Check(first.acquire(path.c_str())==0,"first profile owner acquires lock");
  Check(Busy(second.acquire(path.c_str())),"another descriptor cannot own the same profile");
  Check(first.acquire(path.c_str())==EALREADY,"reacquiring cannot drop an existing ownership lock");
  Check(independent.acquire(other.c_str())==0,"separate Main and Development paths can coexist");
  struct stat value{};
  Check(stat(path.c_str(),&value)==0&&(value.st_mode&0777)==0600,"lock file is private");
 }
 {
  TAInstanceLock after;
  Check(std::filesystem::exists(path)&&after.acquire(path.c_str())==0,"release preserves the inode and permits the next owner");
 }
 auto pending=std::filesystem::path(root)/"pending.lock";
 int pendingFD=open(pending.c_str(),O_CREAT|O_RDWR,0600);
 const char marker[]="owned incomplete update";
 Check(pendingFD>=0&&write(pendingFD,marker,sizeof(marker))==sizeof(marker)&&fsync(pendingFD)==0,"interrupted-update marker is durable without a live owner");
 close(pendingFD);
 {TAInstanceLock lock;Check(lock.acquire(pending.c_str())==EINPROGRESS,"pending update refuses startup after its owner has exited");}
 struct stat pendingState{};
 Check(stat(pending.c_str(),&pendingState)==0&&pendingState.st_size==sizeof(marker),"normal startup never erases the pending marker");
 pendingFD=open(pending.c_str(),O_RDWR);
 Check(pendingFD>=0&&flock(pendingFD,LOCK_EX|LOCK_NB)==0,"recovery can own the inode after pending-start refusal");
 Check(ftruncate(pendingFD,0)==0&&fsync(pendingFD)==0,"owned recovery clears only its completed fixture marker");
 close(pendingFD);
 {TAInstanceLock lock;Check(lock.acquire(pending.c_str())==0,"completed recovery permits the next normal owner");}
 auto target=std::filesystem::path(root)/"outside";
 int fd=open(target.c_str(),O_CREAT|O_WRONLY,0644);Check(fd>=0,"unsafe-path target created");close(fd);
 auto link=std::filesystem::path(root)/"symlink.lock";
 Check(symlink(target.c_str(),link.c_str())==0,"unsafe symlink fixture created");
 {TAInstanceLock lock;Check(lock.acquire(link.c_str())!=0,"symlink cannot become a profile lock");}
 auto hard=std::filesystem::path(root)/"hardlink.lock";
 Check(::link(target.c_str(),hard.c_str())==0,"hard-link fixture created");
 {TAInstanceLock lock;Check(lock.acquire(hard.c_str())!=0,"multiply linked file cannot become a profile lock");}
 {TAInstanceLock lock;Check(lock.acquire(root)!=0,"directory cannot become a profile lock");}
 auto crash=std::filesystem::path(root)/"crash.lock";
 int pipeFD[2];Check(pipe(pipeFD)==0,"crash-owner coordination pipe created");
 pid_t child=fork();Check(child>=0,"crash-owner child created");
 if(child==0) {
  close(pipeFD[0]);TAInstanceLock lock;
  char signal=lock.acquire(crash.c_str())==0?'Y':'N';write(pipeFD[1],&signal,1);close(pipeFD[1]);
  if(signal!='Y')_exit(2);
  while(true)pause();
 }
 children.push_back(child);
 close(pipeFD[1]);char ready=0;Check(read(pipeFD[0],&ready,1)==1&&ready=='Y',"child owns profile before crash");close(pipeFD[0]);
 {TAInstanceLock lock;Check(Busy(lock.acquire(crash.c_str())),"live child excludes a second owner");}
 Check(kill(child,SIGKILL)==0&&waitpid(child,nullptr,0)==child,"owned fixture process terminated and reaped");
 {TAInstanceLock lock;Check(lock.acquire(crash.c_str())==0,"crashed owner releases lock without deleting the stale file");}
 auto exec=std::filesystem::path(root)/"exec.lock";
 Check(pipe(pipeFD)==0,"exec coordination pipe created");
 Check(fcntl(pipeFD[1],F_SETFD,FD_CLOEXEC)==0,"exec signal pipe closes on exec");
 pid_t helper;
 {
  TAInstanceLock lock;Check(lock.acquire(exec.c_str())==0,"exec fixture owner acquired lock");
  helper=fork();Check(helper>=0,"helper process created");
  if(helper==0){close(pipeFD[0]);execl("/bin/sleep","sleep","3",nullptr);_exit(127);}
  children.push_back(helper);
  close(pipeFD[1]);char end;Check(read(pipeFD[0],&end,1)==0,"helper completed exec");close(pipeFD[0]);
 }
 Check(waitpid(helper,nullptr,WNOHANG)==0,"exec helper remains alive after parent releases ownership");
 {TAInstanceLock lock;Check(lock.acquire(exec.c_str())==0,"exec helper does not retain the parent profile lock");}
 int status=0;
 Check(waitpid(helper,&status,0)==helper&&WIFEXITED(status)&&WEXITSTATUS(status)==0,"owned helper completed and reaped");
 std::filesystem::remove_all(root);
}
