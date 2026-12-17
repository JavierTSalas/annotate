import json, os, re
R='/home/user/repo'; B=f'{R}/Brand'; D=f'{R}/docs/brand'
for p in ['mark','icon/AppIcon.appiconset','menubar','tokens']: os.makedirs(f'{B}/{p}',exist_ok=True)
os.makedirs(f'{D}/source',exist_ok=True)
P="M20 76 C31 60 41 42 48.5 28.5 C50.6 24.8 53.4 24.8 55.5 28.5 C62.5 42 70.5 58 81 72"
CORAL="#FF5B45"
def grad(gid,color,x1,x2,op): return f'<linearGradient id="{gid}" gradientUnits="userSpaceOnUse" x1="{x1}" y1="0" x2="{x2}" y2="0"><stop offset="0" stop-color="{color}"/><stop offset="1" stop-color="{color}" stop-opacity="{op}"/></linearGradient>'
def w(path,s): open(path,'w').write(s.strip()+'\n')
# mark
w(f'{B}/mark/annotate-mark.svg',f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="12 16 78 70" width="78" height="70"><title>Annotate mark</title><defs>{grad("g",CORAL,54,84,0.06)}</defs><path d="{P}" fill="none" stroke="url(#g)" stroke-width="9" stroke-linecap="round" stroke-linejoin="round"/></svg>')
w(f'{B}/mark/annotate-mark-black.svg',f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="12 16 78 70" width="78" height="70"><title>Annotate mark, one color</title><defs>{grad("g","#000000",54,84,0.12)}</defs><path d="{P}" fill="none" stroke="url(#g)" stroke-width="9" stroke-linecap="round" stroke-linejoin="round"/></svg>')
# icon variants
def variant(px):
    if px<=16: return 15,(60,96),0.45,False
    if px<=32: return 12,(56,90),0.25,False
    if px<=64: return 10,(54,86),0.12,False
    return 9,(54,84),0.06,True
def icon_svg(px):
    st,(x1,x2),op,glow=variant(px)
    # macOS grid: 1024 canvas, 824 body at 100, radius 185
    filt='<filter id="glow" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="2.2" result="b"/><feColorMatrix in="b" values="0 0 0 0 1  0 0 0 0 0.357  0 0 0 0 0.27  0 0 0 0.45 0"/><feMerge><feMergeNode/><feMergeNode in="SourceGraphic"/></feMerge></filter>' if glow else ''
    shadow='<filter id="sh" x="-20%" y="-20%" width="140%" height="150%"><feDropShadow dx="0" dy="12" stdDeviation="14" flood-color="#000" flood-opacity="0.45"/></filter>' if px>=64 else ''
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024"><title>Annotate app icon</title><defs>
<linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#25252A"/><stop offset="1" stop-color="#0C0C0E"/></linearGradient>
<linearGradient id="hi" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFFFFF" stop-opacity="0.16"/><stop offset="0.12" stop-color="#FFFFFF" stop-opacity="0"/></linearGradient>
{grad("ink",CORAL,x1,x2,op)}{filt}{shadow}</defs>
<rect x="100" y="100" width="824" height="824" rx="185" fill="url(#bg)"{' filter="url(#sh)"' if shadow else ''}/>
<rect x="101" y="101" width="822" height="822" rx="184" fill="none" stroke="url(#hi)" stroke-width="2"/>
<rect x="100.5" y="100.5" width="823" height="823" rx="184.5" fill="none" stroke="#FFFFFF" stroke-opacity="0.05"/>
<g transform="translate(224 224) scale(5.76)"><path d="{P}" fill="none" stroke="url(#ink)" stroke-width="{st}" stroke-linecap="round" stroke-linejoin="round"{' filter="url(#glow)"' if glow else ''}/></g>
</svg>'''
w(f'{B}/icon/annotate-icon.svg',icon_svg(1024))
w(f'{B}/icon/annotate-icon-small.svg',icon_svg(32))
w(f'{B}/icon/annotate-icon-16.svg',icon_svg(16))
images=[];renders=[]
for pt in [16,32,128,256,512]:
    for sc in [1,2]:
        px=pt*sc; name=f'icon_{pt}x{pt}{"@2x" if sc==2 else ""}.png'
        images.append({"size":f"{pt}x{pt}","idiom":"mac","filename":name,"scale":f"{sc}x"})
        src='annotate-icon-16.svg' if px<=16 else 'annotate-icon-small.svg' if px<=32 else None
        renders.append({"svg":icon_svg(px),"w":px,"h":px,"out":f'{B}/icon/AppIcon.appiconset/{name}'})
w(f'{B}/icon/AppIcon.appiconset/Contents.json',json.dumps({"images":images,"info":{"version":1,"author":"xcode"}},indent=2))
# menu bar glyphs (18 pt tall, 20 pt wide)
def glyph_off(color="#000000"): return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="12 16 78 70" width="20" height="18"><title>Annotate menu bar, pen off</title><defs>{grad("g",color,54,86,0.18)}</defs><path d="{P}" fill="none" stroke="url(#g)" stroke-width="11" stroke-linecap="round" stroke-linejoin="round"/></svg>'
def glyph_live(): return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 26 18" width="26" height="18"><title>Annotate menu bar, pen live</title><defs>{grad("g","#0A0A0C",54,86,0.3)}</defs><rect x="0" y="0.5" width="26" height="17" rx="5" fill="{CORAL}"/><svg x="4.5" y="1.8" width="17" height="14.4" viewBox="12 16 78 70"><path d="{P}" fill="none" stroke="url(#g)" stroke-width="12" stroke-linecap="round" stroke-linejoin="round"/></svg></svg>'
def rec_dot(): return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 18" width="8" height="18"><title>Annotate menu bar, recording dot</title><circle cx="4" cy="9" r="3.5" fill="{CORAL}"/></svg>'
for n,s,ww,hh in [('glyph-pen-off',glyph_off(),20,18),('glyph-pen-live',glyph_live(),26,18),('glyph-recording-dot',rec_dot(),8,18)]:
    w(f'{B}/menubar/{n}.svg',s)
    for sc in [1,2]:
        renders.append({"svg":s,"w":ww*sc,"h":hh*sc,"out":f'{B}/menubar/{n}{"@2x" if sc==2 else ""}.png'})
# mark png
renders.append({"svg":open(f'{B}/mark/annotate-mark.svg').read(),"w":312,"h":280,"out":f'{B}/mark/annotate-mark.png'})
# tokens
tokens={"$description":"Annotate design tokens v1. Source: identity board, 17 Dec 2026.",
"color":{"signal.coral":{"value":"#FF5B45","use":"Ink, brand, record dot, focus"},"coral.hover":{"value":"#FF7A66","use":"Hover, text links"},"coral.press":{"value":"#E2412D","use":"Pressed state"},
"ink.halo":{"value":"#0D0D0F","alpha":0.55,"width_pt":2,"use":"Edge around ink, so it reads on light content"},
"edge.glow":{"value":"#FF5B45","width_pt":2,"blur_pt":22,"alpha":0.45,"use":"Screen edge while the pen is live"},
"ground":{"value":"#0A0A0C"},"surface":{"value":"#141417"},"raised":{"value":"#1F1F23","alpha":0.86,"backdrop_blur_pt":20,"use":"Floating bar, wheel"},
"hairline":{"value":"#FFFFFF","alpha":0.08},"text":{"value":"#F5F5F7"},"text.secondary":{"value":"#A1A1A8"},"text.tertiary":{"value":"#8A8A93"},"text.onCoral":{"value":"#0A0A0C","use":"Never white on coral (3.1:1)"}},
"contrast_on_ground":{"signal.coral":6.3,"text.secondary":7.4,"text.tertiary":5.4},
"type":{"family":"SF Pro (system)","mono":"SF Mono","web_fallback":"Inter, JetBrains Mono",
"display":{"size":48,"weight":700,"tracking":-0.035},"title":{"size":22,"weight":600,"tracking":-0.015},"body":{"size":15,"weight":400,"line_height":1.5},"mono":{"size":13,"weight":400},"label":{"size":12,"weight":600,"tracking":0.14,"case":"upper"}},
"motion":{"ack_ms":50,"press":{"ms":80,"scale":0.96},"bar_slide_ms":150,"wheel":{"open_ms":120,"hold_ms":180,"scale_from":0.9},"glow_ms":200,"ink_fade_ms":1000,"ink_expiry_s":60,"burst_gap_s":2.5,
"ease_out":[0.2,0.9,0.25,1],"reduce_motion":{"slides":"crossfade","crossfade_ms":100,"ink_fade":"kept"}},
"shape":{"bar":{"height_pt":56,"radius_pt":16,"padding_pt":6,"target_pt":44,"corner_inset_pt":12},"tucked_tab_pt":44,"wheel":{"diameter_pt":280,"center_radius_pt":44,"segments":["Pencil","Redo","Clear all","Eraser","Undo"],"segment_order":"clockwise from top"},
"icon":{"canvas_px":1024,"body_px":824,"body_inset_px":100,"radius_px":185},"menubar_glyph_pt":{"height":18,"width":20}}}
w(f'{B}/tokens/annotate-tokens.json',json.dumps(tokens,indent=2))
json.dump(renders,open('/home/user/gen/renders.json','w'))
print(len(renders))
