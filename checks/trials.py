"""Prepare a balanced, held-out keyboard trial or recover the received clips."""
import os
import ctypes as c
import json
from pathlib import Path
import secrets
import sys
import wave
import numpy as np

D = Path("build")
R = 48000
STEP = R // 2
L = R * 14
N = 24

def read(p):
    with wave.open(str(p)) as w:
        assert (w.getnchannels(), w.getsampwidth(), w.getframerate()) == (1,2,R)
        return np.frombuffer(w.readframes(w.getnframes()), '<i2').astype('f') / 32768

def save(p, x):
    with wave.open(str(p), 'wb') as w:
        w.setparams((1,2,R,0,'NONE','NONE'))
        w.writeframes((np.clip(x,-1,1) * 32767).astype('<i2').tobytes())

def rms(x):
    return np.sqrt(np.mean(x*x))

def calibrated():
    x = read(D/'typing.wav')
    x *= .65 / max(abs(x))
    lib = c.CDLL(os.environ.get('VEILCAST_TEST_LIB',str(D/'rust/release/libveilcast.dylib')))
    ptr = c.c_void_p
    lib.vc_echo_new.argtypes, lib.vc_echo_new.restype = [c.c_uint64], ptr
    lib.vc_echo_free.argtypes, lib.vc_echo_free.restype = [ptr], None
    lib.vc_echo.argtypes = [ptr,ptr,ptr,c.c_uint32,c.c_float]
    lib.vc_echo.restype = c.c_uint32
    lib.vc_echo_play.argtypes, lib.vc_echo_play.restype = [ptr], c.c_bool
    state = lib.vc_echo_new(89)
    def render(mono):
        out = np.zeros((len(mono),2),'f')
        count = lib.vc_echo(state,mono.ctypes.data,out.ctypes.data,len(mono),1.)
        return count, out.mean(axis=1)
    count, silence = render(x[:6*R])
    assert not np.any(silence) and count>256, count
    print('bank',count-256)
    return x, lib, state, render

def prepare():
    x, lib, state, render = calibrated()
    # Pick separated high-energy attacks only from the held-out part.
    rest = x[7*R:]
    peaks = np.max(np.abs(rest[:len(rest)//240*240].reshape(-1,240)), axis=1)
    chosen = []
    for i in np.argsort(-peaks):
        j = int(i*240 + np.argmax(abs(rest[i*240:i*240+240])))
        if j > R//8 and j < len(rest)-R//8 and all(abs(k-j)>R//3 for k in chosen):
            chosen.append(j)
        if len(chosen)==N//2:
            break
    assert len(chosen)==N//2
    other = [rest[j-2400:j+7200].copy() for j in chosen]
    score = []
    for attack in other:
        _, test = render(np.concatenate([np.zeros(19200,'f'),attack,np.zeros(14400,'f')]))
        score.append(bool(np.any(test)))
    print('detector responses in selected real windows',sum(score),len(score))
    if len(sys.argv)>1 and sys.argv[1]=='detect':
        lib.vc_echo_free(state)
        return
    records = [('real',v) for v in other]
    for _ in range(N//2):
        assert lib.vc_echo_play(state)
        _, fake = render(np.zeros(STEP,'f'))
        j = np.argmax(abs(fake))
        assert fake[j] != 0
        records.append(('echo',np.roll(fake,2400-j)[:9600]))
    lib.vc_echo_free(state)
    secrets.SystemRandom().shuffle(records)
    y = np.zeros(L,'f')
    # Broadband synchronization burst outside the test windows.
    y[4800:9600] = np.random.default_rng(23).normal(0,.09,4800)
    gain = min(.025,min(.85*rms(v)/max(abs(v)) for _,v in records))
    for i, (_, v) in enumerate(records):
        t = R+i*STEP+R//8
        y[t:t+len(v)] = v * (gain/rms(v))
    save(D/'trial.wav', y)
    (D/'key.json').write_text(json.dumps([k for k,_ in records]))

def extract(mode,folder):
    y=read(D/'trial.wav')
    x=np.fromfile(D/(mode+'.pcm'),'<f4')
    if not np.isfinite(x).all() or not np.any(x):
        raise RuntimeError('Silent or non-finite receiver')
    ref=y[4800:9600]
    n=1<<(len(x)+len(ref)-1).bit_length()
    corr=np.fft.irfft(np.fft.rfft(x,n)*np.fft.rfft(ref[::-1],n),n)[len(ref)-1:len(x)]
    start=int(np.argmax(abs(corr[4800:len(x)-L+4801])))
    if start+L>len(x): raise RuntimeError(('No full cycle',start,len(x)))
    print(mode,'duration',len(x)/R,'start',start/R)
    folder.mkdir(exist_ok=False)
    results=[]
    # Track jitter-buffer time compression without resampling decoded audio.
    drift = 0
    for i in range(N):
        t=R+i*STEP
        expected=start+t+drift+8400
        # Locate the same pulse following WebRTC playout stalls. Limit the search
        # to less than one half-second interval in either direction.
        if '--acoustic' in sys.argv:
            ref = y[t+6000:t+15600:4]
            left = expected - 2400 - 15360
            window = x[left:expected-2400+15360+9600:4]
            offsets = np.correlate(window, ref, 'valid')
            delta = int(np.argmax(abs(offsets))) * 4 - 15360
            expected += delta
            drift += delta
        radius = 1700 if '--acoustic' in sys.argv else 9000
        search=abs(x[expected-radius:expected+radius])
        delta=int(np.argmax(search))-radius
        if np.max(search)>.003:
            drift+=delta
        v=x[start+t+drift:start+t+drift+STEP]
        assert len(v)==STEP
        lag=np.correlate(v[::4],y[t+6000:t+15600:4],'valid')
        pos=int(np.argmax(abs(lag)))
        segment=v[::4][pos:pos+2400]
        match=float(abs(lag[pos])/(np.linalg.norm(segment)*np.linalg.norm(y[t+6000:t+15600:4])+1e-12))
        results.append((round(match,3),round(float(rms(v)),6)))
        # Keep the received half second unchanged and add equal margins to ease playback.
        save(folder/f'{i+1:02}.wav', np.pad(v,(12000,12000)))
    print('match / rms',results)
    (D/(mode+'.json')).write_text(json.dumps(results))
if __name__ == '__main__':
    if len(sys.argv)==1 or sys.argv[1]=='detect': prepare()
    else: extract(sys.argv[1],Path(sys.argv[2]))
