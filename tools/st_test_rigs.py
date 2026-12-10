"""Gives every AxUnit test of a fixture its own instances (the workspace lint Check.SharedFixture: a fixture field used
by several tests makes them depend on their order).

rigify_text(source) takes a test file with one {TestFixture} class whose VAR block holds the shared fields and whose
non-{Test} methods are helpers, and returns it with a `<Name>Rig` class (the fields and the helpers) and one rig field
per test (`r1`, `r2`, ...) in the fixture; each test's statements use its own rig. Used by gen_golden_frames.py.
"""
import re
import re,sys
def rigify_text(s):
    s=s.replace('\r\n','\n')
    m=re.search(r'( *)\{TestFixture\}\n( *)CLASS (?:PUBLIC )?(?:FINAL )?(\w+)\n',s)
    ind=m.group(2); name=m.group(3)
    head=s[:m.start()]
    end=s.index('END_CLASS',m.end())
    body=s[m.end():end]
    tail=s[end:]
    # fixture fields block
    v=re.search(r'\n? *VAR\n(.*?)\n *END_VAR\n',body,re.S)
    fields_txt=v.group(1)
    fields=re.findall(r'^\s*(\w+)\s*(?:,\s*\w+\s*)*:',fields_txt,re.M)
    fields=[f for f in re.findall(r'^\s*(\w+)\s*:',fields_txt,re.M)]
    rest=body[v.end():]
    # chunks: split at lines starting a doc/comment run or METHOD
    parts=re.findall(r'.*?END_METHOD\n\s*',rest,re.S)
    helpers=[];tests=[];other=[]
    for p in parts:
        if not p.strip(): continue
        mm=re.search(r'METHOD (?:PUBLIC|PRIVATE) (\w+)',p)
        if mm is None: other.append(p); continue
        (tests if '{Test}' in p.split('METHOD ')[0] else helpers).append((mm.group(1),p))
    rig=name+'Rig'
    out=head
    # Rig class
    out+=f"{ind}/// One test's own instances and helpers (a fixture field shared between tests makes them depend on order).\n"
    out+=f"{ind}CLASS PUBLIC {rig}\n{ind}    VAR PUBLIC\n{fields_txt}\n{ind}    END_VAR\n\n"
    for n,p in helpers:
        out+=p.replace('METHOD PRIVATE','METHOD PUBLIC')
    out+=f"{ind}END_CLASS\n\n"
    out+=f"{ind}{{TestFixture}}\n{ind}CLASS {name}\n{ind}    VAR\n"
    for i in range(len(tests)): out+=f"{ind}        r{i+1} : {rig};\n"
    out+=f"{ind}    END_VAR\n\n"
    helper_names=[n for n,_ in helpers]
    for i,(n,p) in enumerate(tests):
        r=f'r{i+1}'
        # split off the METHOD signature part (up to first VAR_TEMP/ first statement) to not touch declarations
        def fix(t):
            for h in helper_names:
                t=t.replace('THIS.'+h+'(',r+'.'+h+'(')
            for f in sorted(fields,key=len,reverse=True):
                t=re.sub(r'(?<![\w.#])'+re.escape(f)+r'(?![\w])(?!\s*:=)(?=\s*[\.\[\),;]|\s*\))',r+'.'+f,t)
                # also field used as value after ':=' (e.g. payload := body) and in expressions
                t=re.sub(r'(?<![\w.#])'+re.escape(f)+r'(?![\w(])(?!\s*:=)',r+'.'+f,t) if False else t
            return t
        # only touch statements, not comments: handle line by line, skipping text after //
        lines=p.split('\n'); res=[]; in_var=False
        for ln in lines:
            code,sep,com=ln.partition('//')
            if re.match(r'\s*VAR',code): in_var=True
            if re.match(r'\s*END_VAR',code): in_var=False; res.append(ln); continue
            if not in_var and 'METHOD' not in code:
                code=fix(code)
            res.append(code+sep+com)
        out+='\n'.join(res)
    out+=tail
    return out

