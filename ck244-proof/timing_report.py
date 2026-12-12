import random, re, sys
from pathlib import Path
from statistics import median
root=Path(sys.argv[1])
rng=random.Random(244)
pattern=[0,1,1,0,1,0,0,1]
for product in ('baseline','candidate'):
 raw=(root/f'{product}-trace.log').read_text()
 matches=re.findall(r'TIMING_AB (\d+) lane=(\d+) episode=(\w+) touch_handler=(\d+) prep=(\d+) wait=(\d+) total=(\d+)',raw)
 assert len(matches)==64,(product,len(matches))
 rows=[(int(i),int(l),e,*[int(t)/1e6 for t in ts]) for i,l,e,*ts in matches]
 assert all(i==j and l==pattern[j%8] and e==('Birch' if j%2==0 else 'Alder') for j,(i,l,e,*_) in enumerate(rows)),product
 groups=[[r[3:] for r in rows if r[1]==arm] for arm in (0,1)]
 print(product, ('A/A identical' if product=='baseline' else 'A capture enabled / B capture bypassed; original request unchanged'))
 for k,name in enumerate(('touch_to_handler','pre_task_capture','post_capture_to_request','touch_to_request')):
  aa,bb=[[r[k] for r in group] for group in groups]
  blocks=[median(r[3+k] for r in rows[i:i+8] if r[1]==0)-median(r[3+k] for r in rows[i:i+8] if r[1]==1) for i in range(0,64,8)]
  sims=sorted(median(rng.choices(blocks,k=len(blocks))) for _ in range(5000))
  print(f'{name} n=32/32 median={median(aa):.4f}/{median(bb):.4f} ms, A-B={median(aa)-median(bb):+.4f} ms, paired-block median={median(blocks):+.4f} ms (bootstrap 95% [{sims[125]:+.4f},{sims[4874]:+.4f}]); blocks {blocks}')
