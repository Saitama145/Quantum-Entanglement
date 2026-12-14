import sys, gzip
import numpy as np, pyhepmc
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt

NMAX = int(sys.argv[1]) if len(sys.argv) > 1 else 1000
PATH = sys.argv[2] if len(sys.argv) > 2 else '/home/vishal/MadGraph7/ttbar_ent/Events/run_06/tag_1_pythia8_events.hepmc.gz'

def mom(p):
    m = p.momentum
    return [m.e, m.px, m.py, m.pz]

def up(p, target):
    for _ in range(100):
        par = list(p.parents)
        same = [q for q in par if q.pid == p.pid]
        if same:
            p = same[0]
            continue
        hit = [q for q in par if abs(q.pid) == target]
        return hit[0] if hit else None
    return None

T, TB, LP, LM = [], [], [], []
n = 0
try:
    f = pyhepmc.open(PATH)
except Exception:
    f = pyhepmc.open(gzip.open(PATH, 'rb'))
with f:
    for evt in f:
        n += 1
        lp, lm = [], []
        for p in evt.particles:
            if p.status != 1 or abs(p.pid) not in (11, 13):
                continue
            w = up(p, 24)
            top = up(w, 6) if w is not None else None
            if top is None:
                continue
            if p.pid < 0 and top.pid == 6:
                lp.append((p, top))
            if p.pid > 0 and top.pid == -6:
                lm.append((p, top))
        if len(lp) == 1 and len(lm) == 1:
            LP.append(mom(lp[0][0])); T.append(mom(lp[0][1]))
            LM.append(mom(lm[0][0])); TB.append(mom(lm[0][1]))
        if n >= NMAX:
            break

print('events read:', n, ' accepted:', len(T))
if len(T) < 5:
    sys.exit('too few accepted events, send me this output')
t, tb, lp, lm = (np.array(x) for x in (T, TB, LP, LM))

def boost(p, ref):
    b = ref[:, 1:] / ref[:, 0][:, None]
    b2 = np.sum(b * b, axis=1)
    g = 1.0 / np.sqrt(1.0 - b2)
    bp = np.sum(b * p[:, 1:], axis=1)
    E = g * (p[:, 0] - bp)
    p3 = p[:, 1:] + (((g - 1.0) / b2) * bp - g * p[:, 0])[:, None] * b
    return np.column_stack([E, p3])

tt = t + tb
lp2 = boost(boost(lp, tt), boost(t, tt))
lm2 = boost(boost(lm, tt), boost(tb, tt))
u = lp2[:, 1:] / np.linalg.norm(lp2[:, 1:], axis=1)[:, None]
v = lm2[:, 1:] / np.linalg.norm(lm2[:, 1:], axis=1)[:, None]
c = np.sum(u * v, axis=1)
mtt = np.sqrt(np.maximum(tt[:, 0]**2 - np.sum(tt[:, 1:]**2, axis=1), 0))

print('window        N     D (Pythia8)')
for name, lo, hi in [('340-380', 340, 380), ('380-500', 380, 500), ('>500', 500, 1e9), ('all', 0, 1e9)]:
    s = (mtt >= lo) & (mtt < hi)
    if s.sum() > 2:
        print(f'{name:<9} {s.sum():5d}   {-3*c[s].mean():+.3f} +- {3*c[s].std()/np.sqrt(s.sum()):.3f}')

s = (mtt >= 340) & (mtt < 380)
if s.sum() > 5:
    D = -3 * c[s].mean()
    x = np.linspace(-1, 1, 100)
    plt.figure(figsize=(6, 4.5))
    plt.hist(c[s], bins=10, range=(-1, 1), density=True, histtype='step', label='MadGraph7 + Pythia8')
    plt.plot(x, 0.5 * (1 - D * x), 'r--', label=f'D = {D:.3f}')
    plt.xlabel('cos phi'); plt.ylabel('normalised'); plt.legend()
    plt.title('340 < m_tt < 380 GeV (after shower)')
    plt.savefig('pythia_cosphi.png', dpi=150)
    print('saved pythia_cosphi.png')
