// RingGuard: the last check on every packet before it may be written to the ring.
// Source of truth: ring_guard.py (its `_verdict`, checked through the guard golden written by
// tools/make_guard_golden.py) plus the tightened payload shapes of the iPhone plan ("The guard"),
// with every packet layout from docs/PROTOCOL.md (clean-room).
import RingTime
