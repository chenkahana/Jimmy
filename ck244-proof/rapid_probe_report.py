from pathlib import Path
import re,sys,collections
root=Path(sys.argv[1])
bins=(0,10,25,50,100,180,1000)
by_bin=collections.defaultdict(dict)
ok=True
for product in ('baseline','candidate'):
 trace=(root/f'{product}-trace.log').read_text()
 logs=(root/f'{product}-RapidProbe.log').read_text()
 print(product)
 groups={}
 for line in trace.splitlines():
  pid=re.search(r'Jimmy\[(\d+):',line)
  if not pid:continue
  group=groups.setdefault(pid[1],[])
  group.append(line)
 relevant=[(pid, ls) for pid,ls in groups.items() if any('FIXTURE rapid-probe ' in l for l in ls)]
 ui=re.findall(r'PROBE_SAMPLE (\d+) nominal=(\S+) settled=(.*)',logs)
 if len(relevant)!=9 or len(ui)!=9:
  print(f'Coverage incomplete: {len(relevant)} native launches, {len(ui)} settled UI observations, expected 9 each')
  ok=False
 for j,(pid,ls) in enumerate(relevant):
  ls=ls[next(i for i,line in enumerate(ls) if 'FIXTURE rapid-probe ' in line)+1:]
  rs=[(title,int(h),int(d),int(t)) for title,h,d,t in re.findall(r'REQUEST rapid-probe (\w+) start=(\d+) delta_ns=(\d+) touch_ns=(-?\d+)','\n'.join(ls))]
  stages=[r for l in ls if (r:=re.search(r'PLAYBACK (\w+ \w+)',l))]
  if len(rs)!=2 or [r[0] for r in rs]!=['Birch','Cedar'] or any(r[-1]<0 for r in rs):
   print(f'pid {pid}: not a valid distinct pair: {rs}')
   ok=False
   continue
  totals=[(h,h+d,h+d-t) for _,h,d,t in rs]
  handler,entry,touch=[(b-a)/1e6 for a,b in zip(*totals)]
  witness=[m[1] for m in stages]
  final=[m for m in witness if m.startswith('PUBLISH ')]
  final=final[-1].split()[-1] if final else '(none)'
  count_flights=sum('FLIGHT rapid-probe' in l for l in ls)
  label=ui[j][2] if len(ui)==len(relevant) else '(unpaired)'
  print(f'pid={pid} sample={j} UIKit spacing={touch:.3f} ms, handler spacing={handler:.3f} ms, request spacing={entry:.3f} ms, publish-final={final}, ui={label}, flights={count_flights}')
  print('    '+ ' -> '.join(witness))
  if not 0<touch<180 or count_flights or sum(s.startswith('PUBLISH ') for s in witness)!=2 or sum(s.startswith('ENQUEUE_RETURN ') for s in witness)!=2:
   print('    Invalid diagnostic sample: verify actual touch spacing, flight or request completion.')
   ok=False
   continue
  for lo,hi in zip(bins,bins[1:]):
   if lo<=entry<hi:by_bin[lo,hi].setdefault(product,[]).append((entry,final,label));break
for (lo,hi), occupants in sorted(by_bin.items()):
 print(f'Request gap [{lo},{hi}) ms:',occupants)
 if len(occupants)<2: print('    No cross-head overlap; non-reproduction here cannot distinguish heads.')
if not any(len(v)==2 for v in by_bin.values()):
 print('No common measured request-gap bin. Do not claim cross-head parity.')
print('Diagnostic only; not a substitute for unchanged CK-244 16+4 acceptance.')
sys.exit(0 if ok else 1)
