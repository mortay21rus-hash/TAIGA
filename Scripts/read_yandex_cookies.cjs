// Called only by prepare_cookie_profile.py with stdout as a private pipe.
const fs = require('node:fs');
const {spawn} = require('node:child_process');
if (process.argv.length !== 4 || !fs.fstatSync(1).isFIFO()) process.exit(2);
const child = spawn(process.argv[2], [
  '--headless=new', '--no-first-run', '--no-default-browser-check',
  '--disable-extensions', '--disable-sync', '--disable-background-networking',
  '--disable-component-update', '--disable-session-crashed-bubble',
  '--proxy-server=http://127.0.0.1:9', '--proxy-bypass-list=<-loopback>',
  '--host-resolver-rules=MAP * ~NOTFOUND', '--restore-last-session',
  '--remote-debugging-pipe', '--user-data-dir='+process.argv[3], 'about:blank',
], {stdio:['ignore','ignore','ignore','pipe','pipe']});
let finished = false, sequence = 0, buffer = Buffer.alloc(0);
const pending = new Map();
const exited = new Promise(resolve => child.once('close', code => { finished=true;resolve(code); }));
function fail() {
  for (const job of pending.values()) { clearTimeout(job.timer);job.reject(new Error('Private source failed')); }
  pending.clear();
}
function call(method) {
  return new Promise((resolve,reject) => {
    const id=++sequence;
    const timer=setTimeout(() => { pending.delete(id);reject(new Error('Private source timeout')); },20000);
    pending.set(id,{resolve,reject,timer});
    child.stdio[3].write(JSON.stringify({id,method,params:{}})+'\0', error => { if(error)fail(); });
  });
}
child.on('error', fail);
child.on('exit', fail);
child.stdio[3].on('error', fail);
child.stdio[4].on('error', fail);
child.stdio[4].on('data', chunk => {
  try {
    buffer=Buffer.concat([buffer,chunk]);
    if (buffer.length>32*1024*1024) throw new Error('Private source size limit');
    let end;
    while((end=buffer.indexOf(0))>=0) {
      const raw=buffer.subarray(0,end);buffer=buffer.subarray(end+1);
      if(!raw.length)continue;
      const message=JSON.parse(raw.toString('utf8'));
      const job=pending.get(message.id);
      if(job) {
        pending.delete(message.id);clearTimeout(job.timer);
        message.error ? job.reject(new Error('Private source command failed')) : job.resolve(message.result);
      }
    }
  } catch (_) { fail();child.kill('SIGTERM'); }
});
const deadline=setTimeout(() => { fail();child.kill('SIGTERM'); },25000);
(async () => {
  try {
    const version=await call('Browser.getVersion');
    const {cookies}=await call('Storage.getCookies');
    const result=JSON.stringify({cookies,version:version.product});
    if(Buffer.byteLength(result)>16*1024*1024)throw new Error('Private source size limit');
    await call('Browser.close');
    if(await exited!==0)throw new Error('Private source exit failed');
    process.stdout.write(result);
  } catch (_) {
    process.exitCode=1;
  } finally {
    clearTimeout(deadline);fail();
    if(!finished) {
      child.kill('SIGTERM');
      const kill=setTimeout(() => child.kill('SIGKILL'),3000);
      await exited;clearTimeout(kill);
    }
  }
})();
