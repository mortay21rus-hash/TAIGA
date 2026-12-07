#!/usr/bin/env python3
"""Optional native acceptance against a caller-selected public store package.
The package is verified but never installed or executed.
"""
import argparse,hashlib,json,pathlib,subprocess,tempfile

def main():
 parser=argparse.ArgumentParser(description=__doc__)
 parser.add_argument('binary',type=pathlib.Path);parser.add_argument('package',type=pathlib.Path);parser.add_argument('extension_id')
 args=parser.parse_args()
 if len(args.extension_id)!=32 or any(c not in 'abcdefghijklmnop' for c in args.extension_id):raise SystemExit('Invalid expected extension ID')
 if args.package.stat().st_size>64*1024*1024:raise SystemExit('Package exceeds 64 MiB')
 data=args.package.read_bytes();digest=hashlib.sha256(data).hexdigest();results={}
 def check(name,path,ident,sha,accept):
  process=subprocess.run([str(args.binary.resolve()),str(path.resolve()),ident,sha],text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=30)
  results[name]={'exit':process.returncode,'output':process.stdout.strip()}
  if (process.returncode==0)!=accept:raise AssertionError(results[name])
 check('originalProductionProof',args.package,args.extension_id,digest,True)
 check('wrongHash',args.package,args.extension_id,'0'*64 if digest!='0'*64 else '1'*64,False)
 wrong_id=('a' if args.extension_id[0]!='a' else 'b')+args.extension_id[1:]
 check('wrongID',args.package,wrong_id,digest,False)
 with tempfile.TemporaryDirectory(prefix='taiga-crx-verify-') as directory:
  damaged=bytearray(data)
  if len(damaged)<20:raise AssertionError('Invalid original package')
  damaged[-20]^=1;path=pathlib.Path(directory)/'modified.crx';path.write_bytes(damaged)
  check('modifiedWithMatchingHash',path,args.extension_id,hashlib.sha256(damaged).hexdigest(),False)
 if hashlib.sha256(args.package.read_bytes()).hexdigest()!=digest:raise AssertionError('Source package changed')
 print(json.dumps({'acceptedOnlyOriginal':True,'sourceUnchanged':True,'neverInstalledOrExecuted':True,'cases':results},ensure_ascii=False))
if __name__=='__main__':main()
