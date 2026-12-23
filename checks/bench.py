import sys,time,cv2,numpy as np
sys.path.insert(0,'windows')
from engine import Processor,Settings,core
from collections import defaultdict
def watch(obj,fn,key):
 orig=getattr(obj,fn)
 def timed(*args):
  t=time.perf_counter();out=orig(*args);stats[key].append(1000*(time.perf_counter()-t));return out
 setattr(obj,fn,timed)
for fn in ['vc_video_text','vc_gaze_mode','vc_call_eyes_pose','vc_shoulders_masked','vc_shoulder_contour']: watch(core,fn,fn)
for clip, reuse in [('akiyo',False),('akiyo',True),('johnny',True),('johnny',False)]:
 stats=defaultdict(list)
 cap=cv2.VideoCapture('build/fixtures/'+clip+'.mp4')
 with Processor() as p:
  p.seed=89
  watch(p.face,'process','face');watch(p.segment,'process','mask')
  for i in range(90):
   if not reuse: p.mask_cache.reset()
   ok,f=cap.read();t=time.perf_counter();p.process(f,i/30,Settings(mode=3));stats['total'].append((time.perf_counter()-t)*1000)
 cap.release()
 for k in ('mask','total'):
  v=stats[k];print('PAIR',clip,reuse,k,len(v),np.round(np.percentile(v,[50,95]),2),sum(x>1000/30 for x in v))
