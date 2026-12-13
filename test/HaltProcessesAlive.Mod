MODULE HaltProcessesAlive; (* pid 0, a group of processes, halts *)

IMPORT UnixProcesses;

VAR ok: BOOLEAN;

BEGIN
  ok := UnixProcesses.Alive(0)
END HaltProcessesAlive.
