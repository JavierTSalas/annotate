import re,json
F='/tmp/fonts'
ff=''.join(f"@font-face{{font-family:Inter;font-weight:{w};src:url(file://{F}/fontsource-inter-5.3.2/files/inter-latin-{w}-normal.woff2)}}" for w in (400,500,600,700))
ff+=''.join(f"@font-face{{font-family:'JetBrains Mono';font-weight:{w};src:url(file://{F}/fontsource-jetbrains-mono-5.3.1/files/jetbrains-mono-latin-{w}-normal.woff2)}}" for w in (400,500))
out=[]
for name,wd,ht in [('Main',1440,1760),('Marks',1440,1000),('Onboarding',1440,1080),('Hero',1280,640)]:
    s=open(f'/home/user/board/project/{name}.dc.html').read()
    style=re.search(r'<style>(.*?)</style>',s,re.S).group(1)
    body=re.search(r'</helmet>(.*)</x-dc>',s,re.S).group(1)
    assert '{{' not in body,name
    html=f'<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Annotate {name}</title><style>{ff}{style}</style></head><body>{body}</body></html>'
    p=f'/home/user/gen/{name}.html'; open(p,'w').write(html)
    # source copy without file:// fonts
    src=f'<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Annotate {name}</title><style>{style}</style></head><body>{body}</body></html>'
    open(f'/home/user/repo/docs/brand/source/{name.lower()}.html','w').write(src)
    out.append({"html":p,"w":wd,"h":ht,"out":f"/home/user/repo/docs/brand/{ {'Main':'identity','Marks':'marks','Onboarding':'onboarding','Hero':'hero'}[name]}.png"})
json.dump(out,open('/home/user/gen/boards.json','w'))
