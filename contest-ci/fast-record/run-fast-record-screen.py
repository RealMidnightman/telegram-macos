#!/usr/bin/env python3
import argparse, ast, json, math, os, re, statistics, subprocess
from pathlib import Path
TEST="LoomTests.LocalVoiceFastRecordTests/testVoicePlaybackSeededPortableLayout"
REG="LoomTests.LocalVoiceFastRecordTests/testNestedScopeSelectorAndActionSafety"
SAMPLE=re.compile(r"^PRUNE_SAMPLE (\d+) count=(\d+) ms=([\d.eE+-]+) p50=([\d.eE+-]+) p95=([\d.eE+-]+) activeFrames=(\d+) activeSum=([\d.eE+-]+) activeP95=([\d.eE+-]+) patchedRows=(\d+) speakerActions=(\d+) scrollActions=(\d+) checksum=(\d+) measures=(\d+) evals=(\d+) rowUpdates=(\d+) elements=(\d+)$",re.M)
def pct(v,p):
    a=sorted(v);return a[min(len(a)-1,max(0,math.ceil(len(a)*p)-1))]
def parse(body,mode,frames,samples,proof):
    assert f"PRUNE_FLAGS enabled={mode} counting={int(proof)} frames={frames}" in body
    timings={};active={}
    for line in body.splitlines():
        if line.startswith("PRUNE_TIMES "):
            i,series=line.removeprefix("PRUNE_TIMES ").split(" ",1);timings[int(i)]=ast.literal_eval(series)
        if line.startswith("PRUNE_ACTIVE_FRAMES "):
            i,series=line.removeprefix("PRUNE_ACTIVE_FRAMES ").split(" ",1);active[int(i)]=ast.literal_eval(series)
    rows=[]
    for i,count,total,p50,p95,activeCount,activeSum,activeP95,patched,speakers,scroll,checksum,measures,evals,rowupdates,elements in SAMPLE.findall(body):
        i=int(i);vals=timings[i];act=active[i]
        assert int(count)==frames==len(vals)
        assert int(activeCount)==len(act)>0
        av=[vals[j] for j in act]
        assert int(patched)>0 and int(speakers)==(frames+3)//4
        for actual,expected in [(sum(vals),total),(pct(vals,.5),p50),(pct(vals,.95),p95),(sum(av),activeSum),(pct(av,.95),activeP95)]:
            assert math.isclose(actual/1e6,float(expected),rel_tol=1e-9)
        rows.append(dict(index=i,semantic=[int(x) for x in [patched,speakers,scroll,checksum,measures,evals,rowupdates,elements]],activeFrames=act,times=[x/1e6 for x in vals],active=[x/1e6 for x in av],total=float(total),activeSum=float(activeSum)))
    assert len(rows)==samples
    result=dict(rows=rows)
    if proof:
        m=re.search(r"^PRUNE_PROOFS (\[.*\])$",body,re.M);assert m
        checksums=ast.literal_eval(m.group(1));assert len(checksums)==frames
        m=re.search(r"^PRUNE_VISITS visits=(\d+) checks=(\d+) skips=(\d+)$",body,re.M);assert m
        visits,checks,hits=map(int,m.groups());assert visits>0 and checks>0
        if mode: assert 0<hits<=checks
        else: assert hits==0
        result.update(checksums=checksums,visits=visits,checks=checks,hits=hits)
    return result
def metrics(rows):
    t=[x for row in rows for x in row["times"]];a=[x for row in rows for x in row["active"]]
    sums=[r["total"] for r in rows];activeSums=[r["activeSum"] for r in rows]
    return dict(samples=len(rows),frames=len(t),activeFrames=len(a),sumMedian=statistics.median(sums),sumP95=pct(sums,.95),frameMedian=statistics.median(t),frameP95=pct(t,.95),activeMedian=statistics.median(a),activeP95=pct(a,.95),activeSumMedian=statistics.median(activeSums),activeSumP95=pct(activeSums,.95))
def run(a,mode,frames,samples,proof,log,test=TEST):
    env=dict(os.environ,LOOM_FAST_RECORD_ENABLED=str(mode),LOOM_FAST_RECORD_COUNTING=str(int(proof)),LOOM_PRUNE_PROOF=str(int(proof)),LOOM_PRUNE_FRAMES=str(frames),LOOM_PRUNE_SAMPLES=str(samples),LOOM_SCENE_PATH=str(a.scenes.resolve()))
    r=subprocess.run([str(a.binary.resolve()),test],env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
    log.write_text(r.stdout)
    print(f"\n=== {log.name} ===\n{r.stdout}",flush=True)
    r.check_returncode()
    if test==REG: return sorted(re.findall(r"^PRUNE_REGRESSION .*$",r.stdout,re.M))
    return parse(r.stdout,mode,frames,samples,proof)
def main():
    p=argparse.ArgumentParser()
    p.add_argument("--binary",required=True,type=Path);p.add_argument("--out",required=True,type=Path)
    p.add_argument("--scenes",required=True,type=Path);p.add_argument("--proof",action="store_true")
    p.add_argument("--frames",type=int,default=480);p.add_argument("--samples",type=int,default=12);p.add_argument("--pairs",type=int,default=8)
    p.add_argument("--reverse-first",action="store_true")
    a=p.parse_args();a.out.mkdir(parents=True,exist_ok=True)
    def semantic(row):return [row["semantic"],row["activeFrames"]]
    if a.proof:
        off,on=[run(a,m,a.frames,1,True,a.out/f"proof-{m}.log") for m in (0,1)]
        assert off["checksums"]==on["checksums"],"frame semantic mismatch"
        assert semantic(off["rows"][0])==semantic(on["rows"][0]),"terminal/action mismatch"
        assert on["visits"]==off["visits"] and on["checks"]==off["checks"],"scope of record matching changed"
        regs=[run(a,m,a.frames,1,True,a.out/f"regression-{m}.log",REG) for m in (0,1)]
        assert len(regs[0])==2 and regs[0]==regs[1],"regression checksum mismatch"
        summary=dict(semantic=semantic(off["rows"][0]),visits=off["visits"],checks=on["checks"],fastHits=on["hits"],regressions=regs[0])
    else:
        expected=None;col={0:[],1:[]};pairs=[]
        for pair in range(a.pairs):
            order=[0,1] if (pair+int(a.reverse_first))%2==0 else [1,0];results={}
            for mode in order:
                r=run(a,mode,a.frames,a.samples,False,a.out/f"pair-{pair:02d}-{mode}.log")
                for row in r["rows"]:
                    s=semantic(row)
                    if expected is None:expected=s
                    assert s==expected,"semantic mismatch across timed samples"
                col[mode].extend(r["rows"]);results[str(mode)]=metrics(r["rows"])
            pairs.append(results);print(pair,order,json.dumps(results),flush=True)
        summary=dict(semantic=expected,summary={str(k):metrics(v) for k,v in col.items()},pairs=pairs)
    print(json.dumps(summary,indent=2));(a.out/"summary.json").write_text(json.dumps(summary,indent=2))
if __name__=="__main__":main()
