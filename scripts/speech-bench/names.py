import json,subprocess,wave,struct,os,sys,re,random
if not os.environ.get('ANNOTATE_SUPPORT_DIR') or not os.environ.get('ANNOTATE_SETTINGS_FILE'):
    sys.exit('Set ANNOTATE_SUPPORT_DIR and ANNOTATE_SETTINGS_FILE to temporary places first. See README.md.')
R,d=sys.argv[1:]
names="Dana Priya Otto Joaquin Siobhan Nguyen Aaliyah Xiomara Kowalski Oluwaseun Anika Rajesh Mateo Ingrid Tobias Yuki Saoirse Bjorn Leila Dmitri".split()
said=["{0} owns the release this week.","Can you ask {0} to review it?","I talked to {0} and {1} about the budget yesterday."]
voices=['Samantha','Daniel','Karen','Moira']
random.seed(3)
env=dict(os.environ)
def audio(path,items,noise):
    out=[]
    for i,(v,t) in enumerate(items):
        p=f'{d}/audio/_n.wav'; subprocess.run(['say','-v',v,'-o',p,'--data-format=LEI16@16000',t],check=True)
        w=wave.open(p); n=w.getnframes(); out+=struct.unpack('<%dh'%n,w.readframes(n)); out+=[0]*11200
    if noise:
        rms=(sum(x*x for x in out)/len(out))**.5; b=0; o=[]
        for x in out: b=0.96*b+random.gauss(0,1)*0.28*rms*0.316; o.append(max(-32768,min(32767,int(x+b*2))))
        out=o
    w=wave.open(path,'wb'); w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000); w.writeframes(struct.pack('<%dh'%len(out),*out)); w.close()
items=[]; want=[]
for i,n in enumerate(names):
    for j,s in enumerate(said):
        o=names[(i+7)%len(names)]; items.append((voices[(i+j)%4],s.format(n,o))); want.append([n]+([o] if '{1}' in s else []))
items.append(('Samantha',"We moved the tables over to Postgres.")); items.append(('Daniel',"We moved the tables over to Postgres.")); 
json.dump(names,open(d+'/names.json','w'))
for noise in (False,True): audio(f'{d}/audio/names{"-noisy" if noise else ""}.wav',items,noise)
total=sum(len(w) for w in want)
def run(eng,f):
    o=subprocess.run([R,'transcribe','--audio',f,'--engine',eng,'--locale','en-US','--json'],capture_output=True,text=True,env=env)
    return ' '.join(s['text'] for s in json.loads(o.stdout))
def score(t):
    t=t.replace('í','i').replace('ø','o').replace('ö','o')
    c={n:len(re.findall(r'\b'+n+r"\b",t)) for n in names}; need={n:sum(w.count(n) for w in want) for n in names}
    return sum(min(c[n],need[n]) for n in names), {n:(c[n],need[n]) for n in names if c[n]!=need[n]}
out={}
for label,eng,dic in (('apple','apple',0),('parakeet','parakeet',0),('parakeet+dict','parakeet',1)):
    f=env['ANNOTATE_SUPPORT_DIR']+'/dictionary.json'
    if os.path.exists(f): os.remove(f)
    if dic:
        for n in names: subprocess.run([R,'dictionary','add',n,'--kind','person'],capture_output=True,env=env,check=True)
    for tag in ('','-noisy'):
        t=run(eng,f'{d}/audio/names{tag}.wav'); out[label+tag]=t; ok,miss=score(t)
        print(f'{label+tag:22} names right {ok}/{total}  wrong {100*(total-ok)/total:.1f}%  {miss}')
    print('   plain check:',re.findall(r'We moved the tables[^.]*\.?',out[label]))
json.dump(out,open(d+'/names-out.json','w'))
