# Negotiate Native Formats and convert at Session edges

Amended by ADR-0036. A Media plane Session declares two capture edge Formats: the capture Format (the AI tap) and the Meeting Format (every Peer link). After a mid-Session native rate change, the AI tap has two conversions in series until the native DSP core (plan F5).

Every platform inspects Endpoint capabilities and selects the promised Session edge Format when available, otherwise choosing the best verified Native Format; failure-first candidate probing is only a fallback when capabilities cannot be discovered. When the Native Format differs, the Communications manager inserts stateful streaming conversion so Transport and local sinks always receive the declared edge Format without replacing the Session or its streams.
