"""Puts the mascot of open.mp4 and end.mp4 on the plain background of the video
(open-c.mp4, end-c.mp4). Run it in the folder with both files; needs numpy."""
import subprocess,sys,numpy as np
W,H=1536,864; BG=np.array([242,239,228.])
def cream(a): # 1 where the felt figure is
    mx=a.max(-1); mn=a.min(-1); sat=(mx-mn); lum=a.mean(-1)
    d=np.maximum((sat-34)/26,(196-lum)/40); return np.clip(d,0,1)
for n,ox,oy in(('open',192,-40),('end',-358,108)):
    r=subprocess.Popen(['ffmpeg','-v','error','-i',n+'.mp4','-vf','scale=%d:%d:flags=lanczos'%(W,H),'-f','rawvideo','-pix_fmt','rgb24','-'],stdout=subprocess.PIPE)
    w=subprocess.Popen(['ffmpeg','-v','error','-y','-f','rawvideo','-pix_fmt','rgb24','-s','1920x1080','-r','24','-i','-','-vf','scale=out_color_matrix=bt709:out_range=tv','-colorspace','bt709','-color_primaries','bt709','-color_trc','bt709','-c:v','libx264','-crf','12','-pix_fmt','yuv420p',n+'-c.mp4'],stdin=subprocess.PIPE)
    while True:
        b=r.stdout.read(W*H*3)
        if len(b)<W*H*3: break
        a=np.frombuffer(b,np.uint8).reshape(H,W,3).astype(np.float32); m=cream(a)[...,None]
        o=(a*m+BG*(1-m)); F=np.empty((1080,1920,3),np.float32); F[:]=BG; y0,x0=max(oy,0),max(ox,0); y1,x1=min(oy+H,1080),min(ox+W,1920); F[y0:y1,x0:x1]=o[y0-oy:y1-oy,x0-ox:x1-ox]; w.stdin.write(F.clip(0,255).round().astype(np.uint8).tobytes())
    w.stdin.close(); w.wait()
