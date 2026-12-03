import re, os, json, sys
AR = re.compile(r'[؀-ۿ]')
root = '/home/claude/src/hashim-erp/apps/web/src'
keys = {}   # key -> first file
pats = {}

def strip_comments(t):
    out=[]; i=0; n=len(t); q=None
    while i<n:
        c=t[i]
        if q:
            out.append(c)
            if c=='\\' and i+1<n: out.append(t[i+1]); i+=2; continue
            if c==q: q=None
            i+=1; continue
        if c in '\'"`': q=c; out.append(c); i+=1; continue
        if t.startswith('//', i):
            j=t.find('\n', i); i = n if j<0 else j; continue
        if t.startswith('/*', i):
            j=t.find('*/', i+2); i = n if j<0 else j+2; continue
        out.append(c); i+=1
    return ''.join(out)

def add(k, f):
    k=re.sub(r'\s+', ' ', k).strip()
    if not k or not AR.search(k): return
    keys.setdefault(k, f)

for dp,_,fs in os.walk(root):
    for fn in fs:
        if not fn.endswith(('.ts','.tsx')): continue
        p=os.path.join(dp,fn); rel=p[len(root)+1:]
        t=strip_comments(open(p).read())
        # template literals
        for m in re.finditer(r'`((?:[^`\\]|\\.)*)`', t, re.S):
            v=m.group(1)
            if not AR.search(v): continue
            if '${' in v:
                # replace top-level ${...} with {n}
                out=''; k=0; i=0; idx=0
                while i < len(v):
                    if v.startswith('${', i):
                        depth=0; j=i+1
                        while j < len(v):
                            if v[j]=='{': depth+=1
                            elif v[j]=='}':
                                depth-=1
                                if depth==0: break
                            j+=1
                        inner=v[i+2:j]
                        # nested arabic literals inside expressions
                        for mm in re.finditer(r"'([^'\n]*)'|\"([^\"\n]*)\"", inner):
                            add(mm.group(1) or mm.group(2) or '', rel)
                        out+='{%d}'%idx; idx+=1; i=j+1
                    else:
                        out+=v[i]; i+=1
                o=re.sub(r'\s+',' ',out).strip()
                if AR.search(re.sub(r'\{\d+\}','',o)):
                    pats.setdefault(o, rel)
            else:
                add(v, rel)
        t2=re.sub(r'`((?:[^`\\]|\\.)*)`', '``', t, flags=re.S)
        for m in re.finditer(r"'((?:[^'\\\n]|\\.)*)'|\"((?:[^\"\\\n]|\\.)*)\"", t2):
            add(m.group(1) if m.group(1) is not None else m.group(2), rel)
        # JSX text: between > and <, split on {...}
        for m in re.finditer(r'>([^<>]*?)<', t2, re.S):
            seg=m.group(1)
            if not AR.search(seg): continue
            # split by braces expressions (shallow)
            for piece in re.split(r'\{[^{}]*(?:\{[^{}]*\}[^{}]*)*\}', seg):
                if '=>' in piece or '(' in piece and ')' in piece and '=' in piece: continue
                add(piece, rel)
# remove keys that are actually code-ish
bad=re.compile(r'[;=]{1}\s*$|^\s*(import|const|let|return)\b')
keys={k:v for k,v in keys.items() if not bad.search(k) and len(k)<400}
json.dump({'keys':keys,'patterns':pats}, open('/home/claude/i18n/extracted.json','w'), ensure_ascii=False, indent=0)
print(len(keys), len(pats), sum(len(k) for k in keys)+sum(len(k) for k in pats))
