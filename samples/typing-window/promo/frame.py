"""First frame for the mascot clips: frame.py app/icon/konbu.png"""
import sys
import numpy as np
from PIL import Image, ImageFilter, ImageDraw
im=Image.open(sys.argv[1]).convert('RGB')
c=im.crop((190,130,834,894)); a=np.asarray(c).astype(float)
bg=np.concatenate([a[:,:25].reshape(-1,3),a[:,-25:].reshape(-1,3)]).mean(0); print('bg',bg.round())
m=Image.new('L',c.size,0); ImageDraw.Draw(m).rectangle((30,20,c.size[0]-31,c.size[1]-16),fill=255); m=m.filter(ImageFilter.GaussianBlur(9))
f=Image.new('RGB',(1920,1080),tuple(int(round(x)) for x in bg)); f.paste(c,((1920-c.size[0])//2,190),m); f.save('start.png')
