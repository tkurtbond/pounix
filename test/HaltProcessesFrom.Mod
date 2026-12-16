MODULE HaltProcessesFrom; (* halts with 110 *)

IMPORT UnixErrors, UnixProcesses;

VAR err: UnixErrors.Error; cmd: UnixProcesses.Command; p: UnixProcesses.Process; ok: BOOLEAN;

BEGIN
  (* true's output isn't a pipe: its out is -1 *)
  ok := UnixProcesses.Start(UnixProcesses.NewCommand("true"), p, err);
  cmd := UnixProcesses.NewCommand("cat"); UnixProcesses.SetInputFrom(cmd, p)
END HaltProcessesFrom.
