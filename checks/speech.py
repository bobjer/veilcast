"""Measure distinct output bursts on the speech control."""
import numpy as np
from trials import calibrated, read, D, R

def measure():
    _, lib, state, render = calibrated()
    try:
        speech = read(D/'speech.wav')
        speech *= .65 / max(abs(speech))
        _, out = render(speech)
    finally:
        lib.vc_echo_free(state)
    active = np.flatnonzero(abs(out)>1e-6)
    events = int(len(active)>0) + int(np.sum(np.diff(active)>R*.15))
    print('speech seconds',len(out)/R,'bursts',events,'per minute',events*60*R/len(out))

if __name__ == '__main__':
    measure()
