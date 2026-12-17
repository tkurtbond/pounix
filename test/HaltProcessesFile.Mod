MODULE HaltProcessesFile; (* halts with 110 *)

IMPORT UnixProcesses;

VAR cmd: UnixProcesses.Command;

BEGIN
  cmd := UnixProcesses.NewCommand("cat"); UnixProcesses.SetInputFile(cmd, -1)
END HaltProcessesFile.
