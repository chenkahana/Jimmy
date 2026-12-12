"""Split probe timestamps; pairing is within blocks, not between binaries."""
import random, re, sys
from pathlib import Path
from statistics import median

root=Path(sys.argv[1])
rng=random.Random(244)
pattern=[0,1,1,0,1,0,0,1]
segments=('touch_to_handler','handler_bookkeeping','sync_handoff_prep',
          'probe_prep_to_submission','task_submission','submitted_to_task_body',
          'task_body_to_argument_ready','arg_ready_to_request_probe','touch_to_request')
for product in ('baseline','candidate'):
    raw=(root/f'{product}-trace.log').read_text()
    matches=re.findall(r'TIMING_AB (\d+) lane=(\d+) episode=(\w+) ns=([0-9,]+)',raw)
    assert len(matches)==64,(product,len(matches))
    rows=[(int(i),int(l),e,*[int(t)/1e6 for t in s.split(',')]) for i,l,e,s in matches]
    assert all(i==j and l==pattern[j%8] and e==('Birch' if j%2==0 else 'Alder')
               and len(ts)==len(segments) and abs(sum(ts[:-1])-ts[-1])<1e-7
               for j,(i,l,e,*ts) in enumerate(rows)),product
    requests=re.findall(r'REQUEST timing-experiment (\w+) start=\d+ delta_ns=(\d+) touch_ns=(\d+)',raw)
    assert len(requests)==64,(product,len(requests))
    assert all(title==row[2] and abs(int(ns)/1e6-row[-1])<1e-7
               for (title,_,ns),row in zip(requests,rows)),product
    flights=re.findall(r'FLIGHT timing-experiment ',raw)
    per_request_flights=[]
    for line in raw.splitlines():
        if 'REQUEST timing-experiment ' in line:
            per_request_flights.append(0)
        elif 'FLIGHT timing-experiment ' in line:
            assert per_request_flights, (product, 'flight before request')
            per_request_flights[-1]+=1
    expected=[int(product=='candidate' and row[1]==0) for row in rows]
    assert per_request_flights==expected, (product,per_request_flights,expected)
    print(product, ('A/A identical' if product=='baseline' else 'A handoff enabled / B handoff bypassed; same playback request'))
    print(f'Validated {len(requests)} corresponding original-boundary requests and {len(flights)} flights.')
    for k,name in enumerate(segments):
        aa,bb=[[r[3+k] for r in rows if r[1]==lane] for lane in (0,1)]
        blocks=[median(r[3+k] for r in rows[i:i+8] if r[1]==0)-median(r[3+k] for r in rows[i:i+8] if r[1]==1)
                for i in range(0,len(rows),8)]
        sims=sorted(median(rng.choices(blocks,k=len(blocks))) for _ in range(10000))
        print(f'{name}: n=32/32 median={median(aa):.4f}/{median(bb):.4f} ms, '
              f'paired-block A−B={median(blocks):+.4f} ms '
              f'(bootstrap 95% [{sims[250]:+.4f},{sims[9749]:+.4f}]); '
              'blocks ['+', '.join(f'{b:+.4f}' for b in blocks)+']')
print('Diagnostic only. Stage probes and control changes prevent this run from certifying the unchanged +1.000 ms proof gate.')
