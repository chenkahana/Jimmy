import math
import struct
import sys
import wave
from pathlib import Path
root = Path(sys.argv[1])
rate = 48000
cycle = bytearray()
for n in range(10 * rate):
    t = n / rate
    if 3 < t < 4.5 or t > 8:
        cycle.extend(bytes(4))
    else:
        a = 0.37 * math.sin(2 * math.pi * 203 * t) + 0.19 * math.sin(2 * math.pi * 533 * t)
        b = 0.34 * math.sin(2 * math.pi * 229 * t) + 0.17 * math.sin(2 * math.pi * 613 * t)
        envelope = 0.4 + 0.6 * math.sin(2 * math.pi * 2.1 * t) ** 2
        cycle.extend(struct.pack('<hh', int(a * envelope * 32767), int(b * envelope * 32767)))
with wave.open(str(root / 'fixture.wav'), 'wb') as output:
    output.setnchannels(2)
    output.setsampwidth(2)
    output.setframerate(rate)
    output.setnframes(1800 * rate)
    for _ in range(180):
        output.writeframesraw(cycle)
