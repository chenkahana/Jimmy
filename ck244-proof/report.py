import re
from pathlib import Path
from statistics import median
import sys

root = Path(sys.argv[1])
cases = {"handoff": 16, "first-play": 1, "rapid": 2, "invalid-anchor": 1, "reduce-motion": 1}
timings = {}
issues = []
for side in ("baseline", "candidate"):
    log = (root / f"{side}-trace.log").read_text()
    for case, n in cases.items():
        rs = re.findall(rf"REQUEST {case} (\w+) start=(\d+) delta_ns=(\d+) touch_ns=(-?\d+)", log)
        seen = [x[0] for x in rs]
        flights = len(re.findall(rf"FLIGHT {case} ", log))
        reduce = re.search(rf"FIXTURE {case} reduce=(true|false)", log)
        print(side, case, "requests", seen, "flights", flights, "Reduce Motion", reduce.group(1) if reduce else "unknown")
        if len(rs) != n:
            issues.append(f"{side} {case}: expected {n} actual Queue requests, saw {len(rs)}")
        if not reduce or (reduce.group(1) == "true") != (case == "reduce-motion"):
            issues.append(f"{side} {case}: wrong or unverified system Reduce Motion state")
        if case == "rapid" and len(rs) == 2:
            separation = (int(rs[1][1]) - int(rs[0][1])) / 1e6
            print("rapid tap separation (ms):", separation)
            if seen != ["Birch", "Cedar"] or not 0 < separation < 180:
                issues.append(f"{side}: the test did not deliver distinct rapid taps inside 180 ms")
        if case == "invalid-anchor" and side == "candidate" and "INVALID_DESTINATION visibleSlot=true forcedZero=true" not in log:
            issues.append("candidate invalid-anchor: no proof a visible accessory registration received invalid bounds")
        expected_flights = n if side == "candidate" and case == "handoff" else 0
        if flights != expected_flights:
            issues.append(f"{case}: unexpected candidate flight count {flights}")
        expected_names = (["Birch", "Alder"] * 8 if case == "handoff" else ["Birch", "Cedar"] if case == "rapid" else ["Birch"])
        if seen != expected_names:
            issues.append(f"{side} {case}: unexpected request ordering {seen}")
        if case == "handoff" and rs:
            handler = sorted(int(x[2]) / 1e6 for x in rs)
            values = sorted(int(x[3]) / 1e6 for x in rs if int(x[3]) >= 0)
            if len(values) != n:
                issues.append(f"{side}: {len(values)}/{n} requests linked to actual UIKit touch-up")
            if values:
                timings[side] = median(values)
                p95 = values[max(0, int(len(values) * .95 + .99999)-1)]
                print(f"{side}, UIKit touch-up receipt to existing AppModel.play entry: n={len(values)} median={median(values):.3f}ms p95={p95:.3f}ms max={max(values):.3f}ms")
                print("touch_samples_ms", values)
            print(f"{side}, Queue button handler to request entry: n={len(handler)} median={median(handler):.3f}ms max={max(handler):.3f}ms")
            print("handler_samples_ms", handler)
if len(timings) == 2:
    delta = timings["candidate"] - timings["baseline"]
    print(f"candidate minus baseline median: {delta:+.3f}ms")
    if delta > 1.0:
        issues.append("median tap-to-request regression exceeds 1 ms")
else:
    issues.append("comparison samples unavailable")
for issue in issues:
    print("UNVERIFIED:", issue)
sys.exit(bool(issues))
