import json,subprocess,wave,struct,random,os,sys
d=sys.argv[1]; demo=json.load(open(os.path.dirname(os.path.abspath(__file__))+'/demo.json')); os.makedirs(d+'/audio',exist_ok=True)
tech=["I moved the Supabase tables over to Postgres last night and the row level security still works.",
"The Vercel preview is green, but the Cloudflare worker times out when Wrangler deploys it.",
"Can you ask Claude Code to open the pull request, and let Codex review the diff?",
"We call OpenRouter first, and fall back to Anthropic when the JSON schema fails.",
"Run kubectl rollout restart on the espresso API, then check Grafana and PostHog.",
"Priya says the HubSpot webhook sends every contact twice, so let's dedupe it in Redis.",
"The SwiftUI view stutters because the NSHostingView lays out three times.",
"Parakeet runs through FluidAudio on the Neural Engine, so no audio leaves the Mac.",
"Otto will write the Terraform module, and Dana owns the GitHub Actions workflow.",
"Let's ship version two point seven on Thursday at nine thirty, after the Figma review."]
plain=["So the main thing I want to cover today is the budget, and then who is on call over the holidays.",
"I think we should wait a week before we tell the customers, because the numbers could still move.",
"Could you send me the slides after this? I did not catch the part about the renewal dates.",
"We lost about fifteen percent of signups on the second page, and nobody knows why yet.",
"If the contract is not signed by Friday, we go with the other vendor, and that is fine with me."]
voices={'me':'Samantha','others':'Daniel'}
def say(text,voice,path): subprocess.run(['say','-v',voice,'-o',path,'--data-format=LEI16@16000',text],check=True)
sets={'demo':[(voices[s],t) for s,t in demo],'tech':[(['Samantha','Daniel','Karen'][i%3],t) for i,t in enumerate(tech)],'plain':[(['Moira','Samantha','Daniel'][i%3],t) for i,t in enumerate(plain)]}
random.seed(7)
for name,lines in sets.items():
    out=[]
    for i,(v,t) in enumerate(lines):
        p=f'{d}/audio/_{name}{i}.wav'; say(t,v,p)
        w=wave.open(p); n=w.getnframes(); out+=struct.unpack('<%dh'%n,w.readframes(n)); out+=[0]*11200; os.remove(p)
    rms=(sum(x*x for x in out)/len(out))**.5
    b=0; noisy=[]
    for x in out:
        b=0.96*b+random.gauss(0,1)*0.28*rms*0.316   # brown-ish room noise, about 10 dB under the voice
        noisy.append(max(-32768,min(32767,int(x+b*2))))
    for tag,data in (('',out),('-noisy',noisy)):
        w=wave.open(f'{d}/audio/{name}{tag}.wav','wb'); w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000); w.writeframes(struct.pack('<%dh'%len(data),*data)); w.close()
    json.dump([t for _,t in lines],open(f'{d}/audio/{name}.json','w')); print(name,round(len(out)/16000,1),'s')
