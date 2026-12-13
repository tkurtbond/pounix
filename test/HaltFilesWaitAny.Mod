MODULE HaltFilesWaitAny; (* more descriptors than WaitAny takes halts *)

IMPORT UnixErrors, UnixFiles;

VAR err: UnixErrors.Error; fds: ARRAY UnixFiles.MaxWait + 1 OF LONGINT;
  ready: ARRAY UnixFiles.MaxWait + 1 OF BOOLEAN; count: LONGINT; ok: BOOLEAN;

BEGIN
  ok := UnixFiles.WaitAny(fds, UnixFiles.MaxWait + 1, 0, ready, count, err)
END HaltFilesWaitAny.
