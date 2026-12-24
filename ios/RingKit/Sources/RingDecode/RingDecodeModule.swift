// RingDecode: pure decoders for ring replies. Bounds-checked, never traps, .toNearestOrEven, en_US_POSIX.
// Source of truth: parsers.py, with docs/PARSER-INTERFACE.md and docs/DECODER-NOTES.md.
//
// Every function takes raw bytes and returns plain values; nothing does I/O or keeps state. Except for
// `RingDecoder.pref`, no function fails on bad input: short, corrupt or unrelated packets are skipped and
// whatever valid data remains is returned. All times are naive wall-clock minutes of the ring's clock.
import RingTime
