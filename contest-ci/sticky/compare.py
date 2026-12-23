import re, sys, statistics
METRICS = ['ms','p50','p95','pureP50','pureP95','mixedP95','recentP95','evaluations','steps']
def read(path):
    data = {}
    for line in open(path):
        m = re.search(r'STICKY_(EMOJI|CHAT)_SAMPLE\s+\d+\s+(.*)', line)
        if m:
            data.setdefault(m[1], []).append(dict(re.findall(r'(\w+)=([0-9.]+)', m[2])))
    return data
a,b = map(read,sys.argv[1:3])
for scene in ('CHAT','EMOJI'):
    assert len(a[scene]) == len(b[scene]) == 120
    print(scene, '120 baseline and 120 candidate samples; ABBA/BAAB')
    for key in ('geometry','rows'):
        xs,ys = [r[key] for r in a[scene]], [r[key] for r in b[scene]]
        assert len(set(xs)) == len(set(ys)) == 1 and xs == ys, (key, set(xs), set(ys))
        print(key, xs[0], 'MATCH')
    for key in METRICS:
        if key not in a[scene][0]:
            continue
        x,y = [statistics.median(float(r[key]) for r in s[scene]) for s in (a,b)]
        print(f'{key}: {x:.6g} -> {y:.6g} ({(y/x-1)*100:+.2f}%)' if x else f'{key}: {x} -> {y}')
    for key in ('evaluations','steps'):
        assert max(float(r[key]) for r in b[scene]) < min(float(r[key]) for r in a[scene]), key
