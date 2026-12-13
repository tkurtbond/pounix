MODULE HaltProcessesPolled; (* Poll on a process waited for halts with 112 *)

IMPORT UnixErrors, UnixProcesses;

VAR err: UnixErrors.Error; p: UnixProcesses.Process; ok, done: BOOLEAN;

BEGIN
  ok := UnixProcesses.Start(UnixProcesses.NewCommand("true"), p, err);
  ok := UnixProcesses.Wait(p, err) & UnixProcesses.Poll(p, done, err)
END HaltProcessesPolled.
