import re, glob, subprocess
SRC='/home/claude/src/hashim-erp/apps/web/src'
def q(sql):
    return subprocess.run(['psql','-h','/tmp/pg','-p','5544','-U','postgres','-d','audit','-At','-F','|','-c',sql],capture_output=True,text=True).stdout.strip().split('\n')
cols={}
for l in q("select c.relname, a.attname from pg_attribute a join pg_class c on c.oid=a.attrelid where c.relnamespace='public'::regnamespace and c.relkind in ('r','v','m') and a.attnum>0 and not a.attisdropped"):
    t,a=l.split('|'); cols.setdefault(t,set()).add(a)
# FKs: (table, col) -> ref table ; and reverse
fks=[]
for l in q("select c.relname, a.attname, r.relname, con.conname from pg_constraint con join pg_class c on c.oid=con.conrelid join pg_class r on r.oid=con.confrelid join pg_attribute a on a.attrelid=con.conrelid and a.attnum=con.conkey[1] where con.contype='f' and c.relnamespace='public'::regnamespace"):
    fks.append(l.split('|'))
def split_top(s):
    out=[];d=0;cur=''
    for ch in s:
        if ch=='(': d+=1
        if ch==')': d-=1
        if ch==',' and d==0: out.append(cur.strip()); cur=''
        else: cur+=ch
    if cur.strip(): out.append(cur.strip())
    return out
problems=[]
def related(base, name, hint):
    # name may be table name or fk column; hint is !xxx
    if hint:
        h=hint
        for t,c,r,cn in fks:
            if cn==h or c==h:
                if t==base and (r==name or name in cols): return r if r==name else name
                if r==base and t==name: return t
        if name in cols: return name
        return None
    if name in cols: return name
    # fk column name used as relation
    for t,c,r,cn in fks:
        if t==base and c==name: return r
    return None
def check_select(base, sel, where):
    for item in split_top(sel):
        item=item.strip()
        if not item or item=='*': continue
        m=re.match(r"^(?:([a-zA-Z_][a-zA-Z0-9_]*)\s*:\s*)?([a-zA-Z_][a-zA-Z0-9_]*)(?:!([a-zA-Z_][a-zA-Z0-9_]*))?(?:!inner|!left)?\s*\((.*)\)$", item, re.S)
        if m:
            name, hint, inner = m.group(2), m.group(3), m.group(4)
            if hint in ('inner','left'): hint=None
            rt=related(base,name,hint)
            if not rt: problems.append(f'{where}: relation {name}{"!"+hint if hint else ""} not found from {base}'); continue
            check_select(rt, inner, where)
            continue
        m=re.match(r"^(?:([a-zA-Z_][a-zA-Z0-9_]*)\s*:\s*)?([a-zA-Z_][a-zA-Z0-9_]*)(?:::[a-z]+)?$", item)
        if m:
            c=m.group(2)
            if c not in cols.get(base,set()): problems.append(f'{where}: column {base}.{c} missing')
        elif 'count' in item: pass
        else: problems.append(f'{where}: unparsed select item {item!r}')
n=0
for f in glob.glob(SRC+'/**/*.ts*', recursive=True):
    s=open(f,encoding='utf-8').read(); rel=f.replace(SRC+'/','')
    for m in re.finditer(r"\.from\(\s*'([a-z_0-9]+)'\s*\)", s):
        if s[max(0,m.start()-8):m.start()].endswith('storage'): continue
        t=m.group(1); line=s[:m.start()].count('\n')+1; where=f'{rel}:{line}'; n+=1
        if t not in cols: problems.append(f'{where}: table {t} missing'); continue
        chain=s[m.end():m.end()+1500]
        # stop chain at first ; or newline-blank heuristics: take until "await"/"const " at line start
        chain=re.split(r"\.from\(|\bsupabase\b", chain)[0]
        chain=re.split(r"\n\s*(?:const|let|if|return|setBusy|toast|\}\)|export|function)\b", chain)[0]
        sm=re.match(r"\s*\.select\(\s*(['`])(.*?)\1", chain, re.S)
        for sm in re.finditer(r"\.select\(\s*(['`])(.*?)\1", chain, re.S):
            sel=sm.group(2)
            if '${' in sel: continue
            check_select(t, re.sub(r'\s+',' ',sel), where)
        for fm in re.finditer(r"\.(eq|neq|gte|lte|gt|lt|in|is|ilike|like|order|not|contains)\(\s*'([a-z_0-9.]+)'", chain):
            c=fm.group(2)
            if '.' in c: continue
            if c not in cols[t]: problems.append(f'{where}: filter/order column {t}.{c} missing')
        for wm in re.finditer(r"\.(insert|update|upsert)\(\s*\{([^{}]*(?:\{[^{}]*\}[^{}]*)*)\}", chain):
            body=wm.group(2)
            for km in re.finditer(r"(?:^|,)\s*([a-z_][a-z0-9_]*)\s*(?=[:,]|$)", body):
                k=km.group(1)
                if k not in cols[t]: problems.append(f'{where}: {wm.group(1)} key {t}.{k} missing')
print('from() calls:', n)
for p in sorted(set(problems)): print(p)
print('problems', len(set(problems)))
