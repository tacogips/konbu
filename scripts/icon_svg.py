"""Draw app/icon/konbu.svg, the kelp mascot: python3 -B scripts/icon_svg.py"""
import math
def env(t):
    a=math.sqrt(max(0,1-(1-t/.24)**2)) if t<.24 else 1.0
    if t>.58:
        u=(t-.58)/.42; a*=1-.62*(u*u*(3-2*u))
    return a
def pts(cx,y0,y1,w,sway,ruf,n,phase,tip,lo=0.0,hi=1.0):
    N=220; L=[];R=[]
    for i in range(N+1):
        t=lo+(hi-lo)*(1-math.cos(math.pi*i/N))/2; y=y0+(y1-y0)*t
        c=cx+sway*math.sin(math.pi*1.55*t+phase)+tip*(1-t)**4
        e=min(1,(t/.22)**1.5)*min(1,(1-t)/.2); h=w*env((t-lo)/(hi-lo) if lo else t)
        L.append((c-h-ruf*e*math.sin(2*math.pi*n*t),y)); R.append((c+h+ruf*e*math.sin(2*math.pi*n*t+1.9),y))
    return L[::-1]+R
def path(p): return 'M'+' L'.join('%.1f %.1f'%q for q in p)+' Z'
def blade(cx,y0,y1,w,sway,ruf,n,phase=0,tip=0.0): return path(pts(cx,y0,y1,w,sway,ruf,n,phase,tip))
def mid(cx,y0,y1,w,sway,phase=0,tip=0.0): return path(pts(cx,y0,y1,w,sway,0,1,phase,tip,.07,.94))
S='#26401f'
svg=f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
<!-- Konbu: a kelp mascot. Original drawing made for this project. -->
<defs>
<linearGradient id="sea" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#e2f8f3"/><stop offset="1" stop-color="#5fc3cc"/></linearGradient>
<linearGradient id="k" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#7f9d3c"/><stop offset="1" stop-color="#47682d"/></linearGradient>
<linearGradient id="b" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#6d8a35"/><stop offset="1" stop-color="#36552a"/></linearGradient>
<clipPath id="tile"><rect x="100" y="100" width="824" height="824" rx="186"/></clipPath>
</defs>
<rect x="100" y="100" width="824" height="824" rx="186" fill="url(#sea)"/>
<g clip-path="url(#tile)">
<g fill="#ffffff" opacity=".8"><circle cx="214" cy="330" r="27"/><circle cx="262" cy="258" r="15"/><circle cx="822" cy="420" r="18"/><circle cx="790" cy="352" r="27"/></g>
<path d="M80 838 C260 792 420 826 520 818 C660 806 800 796 950 842 L950 960 L80 960 Z" fill="#fbe6bd"/>
<g stroke="{S}" stroke-width="13" stroke-linejoin="round">
<g transform="rotate(-27 470 860)"><path d="{blade(470,330,868,62,26,13,4.0,.4,-60)}" fill="url(#b)"/></g>
<g transform="rotate(28 554 860)"><path d="{blade(554,360,868,60,-26,13,3.6,.4,60)}" fill="url(#b)"/></g>
</g>
<path d="{blade(520,158,872,168,24,19,4.4,-.35,64)}" fill="url(#k)" stroke="{S}" stroke-width="17" stroke-linejoin="round"/>
<path d="{mid(520,158,872,88,24,-.35,64)}" fill="#a3bd55" opacity=".5"/>
<!-- holdfast -->
<path d="M512 836 C470 846 436 862 402 896 M512 842 C494 862 480 880 470 908 M512 842 C530 862 544 880 554 908 M512 836 C554 846 588 862 622 896" fill="none" stroke="{S}" stroke-width="30" stroke-linecap="round"/>
<path d="M512 836 C470 846 436 862 402 896 M512 842 C494 862 480 880 470 908 M512 842 C530 862 544 880 554 908 M512 836 C554 846 588 862 622 896" fill="none" stroke="#8a9a4a" stroke-width="12" stroke-linecap="round"/>
<ellipse cx="506" cy="858" rx="86" ry="30" fill="#5c7a34" stroke="{S}" stroke-width="14"/>
<g fill="#1c2b1a"><ellipse cx="446" cy="478" rx="34" ry="43"/><ellipse cx="610" cy="478" rx="34" ry="43"/></g>
<g fill="#ffffff"><circle cx="459" cy="461" r="14"/><circle cx="623" cy="461" r="14"/><circle cx="436" cy="496" r="7"/><circle cx="600" cy="496" r="7"/></g>
<g fill="#ff9a86" opacity=".9"><ellipse cx="412" cy="548" rx="33" ry="21"/><ellipse cx="644" cy="548" rx="33" ry="21"/></g>
<path d="M494 530 C502 576 554 576 562 530 Z" fill="#e8615f" stroke="#1c2b1a" stroke-width="12" stroke-linejoin="round"/>
</g></svg>'''
open(str(__import__('pathlib').Path(__file__).resolve().parents[1] / 'app/icon/konbu.svg'), 'w').write(svg)
