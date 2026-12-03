import re, glob, subprocess, json, sys
SRC='/home/claude/src/hashim-erp/apps/web/src'
calls=[]
for f in glob.glob(SRC+'/**/*.ts*', recursive=True):
    s=open(f,encoding='utf-8').read()
    for m in re.finditer(r"\.rpc\(\s*'([a-z_0-9]+)'\s*(?:,\s*(\{))?", s):
        name=m.group(1); params=None
        if m.group(2):
            # extract balanced braces
            i=m.start(2); d=0
            for j in range(i,len(s)):
                if s[j]=='{': d+=1
                elif s[j]=='}':
                    d-=1
                    if d==0: break
            body=s[i+1:j]
            # top-level keys only
            keys=[]; depth=0; i2=0; expect_key=True
            while i2 < len(body):
                ch=body[i2]
                if ch in '{[(': depth+=1; i2+=1; continue
                if ch in '}])': depth-=1; i2+=1; continue
                if depth==0 and ch==',': expect_key=True; i2+=1; continue
                if depth==0 and expect_key:
                    m2=re.match(r"\s*(?:'([^']+)'|([A-Za-z_][A-Za-z0-9_]*))\s*(:)?", body[i2:])
                    if m2 and (m2.group(1) or m2.group(2)):
                        keys.append(m2.group(1) or m2.group(2)); expect_key=False; i2+=m2.end(); continue
                    if body[i2:].lstrip().startswith('...'): expect_key=False
                i2+=1
            params=keys
        calls.append((name, params, f.replace(SRC+'/',''), s[:m.start()].count('\n')+1))
out=subprocess.run(['psql','-h','/tmp/pg','-p','5544','-U','postgres','-d','audit','-At','-F','|','-c',
 "select proname, coalesce(array_to_string(proargnames[1:pronargs],','),''), pronargdefaults, pronargs from pg_proc where pronamespace='public'::regnamespace"],capture_output=True,text=True).stdout
procs={}
for line in out.strip().split('\n'):
    n,a,d,c=line.split('|'); procs.setdefault(n,[]).append((a.split(',') if a else [], int(d), int(c)))
bad=0
for name,params,f,l in sorted(set((c[0],tuple(c[1]) if c[1] is not None else None,c[2],c[3]) for c in calls)):
    if name not in procs: print('MISSING FN', name, f, l); bad+=1; continue
    if params is None: params=()
    ok=False
    for args,ndef,nargs in procs[name]:
        req=set(args[:nargs-ndef]); allp=set(args)
        if set(params)<=allp and req<=set(params): ok=True
    if not ok: print('ARGS MISMATCH', name, list(params), 'db:', procs[name], f, l); bad+=1
print('calls',len(calls),'distinct fns',len({c[0] for c in calls}),'problems',bad)
