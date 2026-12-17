import json,os,subprocess,sys,re,time
if not os.environ.get('ANNOTATE_SUPPORT_DIR') or not os.environ.get('ANNOTATE_SETTINGS_FILE'):
    sys.exit('Set ANNOTATE_SUPPORT_DIR and ANNOTATE_SETTINGS_FILE to temporary places first. See README.md.')
R,d=sys.argv[1:]
num={'forty-eight thousand':'48000','nine thirty':'930','fifteen percent':'15%','two point seven':'2.7','one f':'1 f','four':'4'}
def norm(t):
    t=t.lower().replace('’',"'")
    for a,b in num.items(): t=t.replace(a,b)
    t=re.sub(r'(\d),(\d)',r'\1\2',t).replace('$','').replace(' dollars','').replace(':','').replace('-',' ')
    return re.sub(r"[^a-z0-9.%' ]",' ',t).replace('. ',' ').strip('. ').split()
def wer(r,h):
    p=list(range(len(h)+1))
    for i,a in enumerate(r,1):
        q=[i]
        for j,b in enumerate(h,1): q.append(min(p[j]+1,q[-1]+1,p[j-1]+(a!=b)))
        p=q
    return p[-1]
tot={}
for eng in ('apple','parakeet'):
    for name in ('plain','demo','tech'):
        ref=norm(' '.join(json.load(open(f'{d}/audio/{name}.json'))))
        for tag in ('','-noisy'):
            t0=time.time()
            o=subprocess.run([R,'transcribe','--audio',f'{d}/audio/{name}{tag}.wav','--engine',eng,'--locale','en-US','--json'],capture_output=True,text=True)
            dt=time.time()-t0
            if o.returncode: print(eng,name,tag,'FAIL',o.stderr[-300:]); continue
            text=' '.join(s['text'] for s in json.loads(o.stdout)); json.dump(json.loads(o.stdout),open(f'{d}/{eng}-{name}{tag}.json','w'))
            h=norm(text); e=wer(ref,h); a=tot.setdefault((eng,tag),[0,0]); a[0]+=e; a[1]+=len(ref)
            print(f'{eng:9}{name+tag:13} errors {e:3}/{len(ref)}  {100*e/len(ref):5.1f}%  {dt:5.1f}s')
for k,(e,n) in tot.items(): print(k,f'{100*e/n:.1f}%')
