"""Cuts the clips into the promotion video. Run it in a folder with the clips; RECORDING.md
says which files it needs and how the cut points were chosen."""
import subprocess
from PIL import Image,ImageDraw,ImageFont
J='/System/Library/Fonts/ヒラギノ角ゴシック W6.ttc'; J3='/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc'; M='/System/Library/Fonts/Menlo.ttc'
BG=(242,239,228); G=(70,98,48); D=(52,56,48); GR=(130,130,118)
f=lambda p,s:ImageFont.truetype(p,s)
def band(name,title,speed):
    i=Image.new('RGBA',(1920,1080),(0,0,0,0)); d=ImageDraw.Draw(i); d.rectangle((0,0,1920,205),fill=BG+(255,)); d.text((154,92),title,font=f(J,62),fill=G)
    if speed: d.text((1766,150),speed,font=f(J3,26),fill=GR,anchor='rm')
    i.save(name)
band('b1.png','打つだけで、文章が変換される','1.5倍速'); band('b2.png','後に続く言葉で、前の単語まで直す','1.5倍速'); band('b3.png','日本語と英語を、切り替えずに','1.5倍速'); band('b4.png','開いたかっこに合う、閉じかっこ',''); band('b5.png','誤変換を、まとめて直す','1.5倍速・一部省略')
i=Image.new('RGBA',(1920,1080),(0,0,0,0)); d=ImageDraw.Draw(i); d.text((960,890),'打つだけで、文脈に合う漢字に。',font=f(J,64),fill=D,anchor='mm'); d.text((960,985),'Mac 用の日本語 IME「Konbu」',font=f(J,42),fill=G,anchor='mm'); i.save('t-open.png')
i=Image.new('RGBA',(1920,1080),(0,0,0,0)); d=ImageDraw.Draw(i); x=850
d.text((x,330),'Konbu',font=f(J,130),fill=G,anchor='lm'); d.text((x,450),'Mac 用の日本語 IME',font=f(J,50),fill=D,anchor='lm')
d.rounded_rectangle((x,530,x+960,630),20,fill=(255,255,255)); d.text((x+34,580),'brew install --cask tacogips/tap/konbu',font=f(M,38),fill=D,anchor='lm')
d.text((x,710),'変換はすべて Mac の中で。打った文字は外に送りません。',font=f(J3,34),fill=D,anchor='lm'); d.text((x,770),'Apple シリコン・macOS 27 以降　MIT ライセンス',font=f(J3,30),fill=GR,anchor='lm'); i.save('t-end.png')
bg='0x%02x%02x%02x'%BG
inp=['open-c.mp4','t-open.png','clip-live.mov','b1.png','clip-across.mov','b2.png','clip-mixed.mov','b3.png','clip-brackets.mov','b4.png','clip-check.mov','b5.png','end-c.mp4','t-end.png','music.mp3']
Z="scale=in_color_matrix=bt709:out_color_matrix=bt709:out_range=tv,"
def fix(d): return f"fps=60,tpad=stop_mode=clone:stop_duration=6,trim=0:{d:.3f},setpts=PTS-STARTPTS,settb=1/60,format=yuv420p,setsar=1"
F=[f"[0:v]trim=0.2:3.9,setpts=PTS-STARTPTS,fps=60[m0];[1:v]format=rgba,fade=in:st=0.5:d=0.4:alpha=1[x0];[m0][x0]overlay=0:0:format=rgb,{fix(3.7)}[v0]"]
seg=[(2,[(3.15,11.2)],1.5),(4,[(3.15,10.95)],1.5),(6,[(2.95,10.6)],1.5),(8,[(3.9,7.6)],1),(10,[(5.0,8.6),(12.2,15.0)],1.5)]; L=[3.7]
for k,(n,cuts,sp) in enumerate(seg,1):
    p=''.join(f"[{n}:v]trim={a}:{b},setpts=(PTS-STARTPTS)/{sp},fps=60,scale=1920:1080:flags=lanczos,tpad=stop_mode=clone:stop_duration=6,trim=0:{(b-a)/sp:.3f},setpts=PTS-STARTPTS,format=gbrp,setsar=1[s{k}{j}];" for j,(a,b) in enumerate(cuts))
    q=''.join(f"[s{k}{j}]" for j in range(len(cuts)))
    F.append(p+f"{q}concat=n={len(cuts)}:v=1[r{k}];[r{k}][{n+1}:v]overlay=0:0:format=rgb,scale=out_color_matrix=bt709:out_range=tv,{fix(sum(b-a for a,b in cuts)/sp)}[v{k}]"); L.append(sum(b-a for a,b in cuts)/sp)
F.append(f"[12:v]trim=0:4.95,setpts=PTS-STARTPTS,fps=60[m6];[13:v]format=rgba,fade=in:st=0.5:d=0.4:alpha=1[x6];[m6][x6]overlay=0:0:format=rgb,{fix(4.95)}[v6]"); L.append(4.95)
cur='v0'; t=L[0]; X=.35
for k in range(1,7):
    F.append(f"[{cur}][v{k}]xfade=transition=fade:duration={X}:offset={t-X:.3f}[y{k}]"); cur=f'y{k}'; t+=L[k]-X
F.append(f"[14:a]atrim=0:{t:.3f},afade=t=out:st={t-1.6:.3f}:d=1.6,loudnorm=I=-18:TP=-2[au]"); print('length',round(t,2))
args=[]
for p in inp: args+= (['-loop','1','-t','12'] if p.endswith('.png') else [])+['-i',p]
subprocess.run(['ffmpeg','-v','error','-y']+args+['-filter_complex',';'.join(F),'-map',f'[{cur}]','-map','[au]','-c:v','libx264','-crf','17','-preset','medium','-pix_fmt','yuv420p','-colorspace','bt709','-color_primaries','bt709','-color_trc','bt709','-r','60','-c:a','aac','-b:a','192k','-ar','48000','-movflags','+faststart','promo.mp4']).returncode and exit(1)
