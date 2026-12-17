MODULE UnixProcesses; (* Programs run as child processes *)

(* Runs a program with its arguments as a list, with no shell between,
   so nothing in them needs quoting; each of its standard streams
   inherited, /dev/null, a pipe to the caller, or, for standard input,
   an earlier child's output, as a shell's pipeline joins them; in the
   caller's directory or another. A program that can't be run fails Start with
   its errno, not a child exiting 127.

   For example:
     cmd := UnixProcesses.NewCommand("openssl");
     UnixProcesses.Add(cmd, "req"); UnixProcesses.Add(cmd, "-new");
     UnixProcesses.SetOutput(cmd, UnixProcesses.null);
     IF UnixProcesses.Start(cmd, p, err) & UnixProcesses.Wait(p, err)
       & p.exited & (p.status = 0) THEN ...

   The child gets SIGPIPE back at its default, though the caller may
   ignore it (posockets' Sockets.IgnoreBrokenPipe), and an empty signal
   mask, and SIGINT and SIGQUIT as they were before IgnoreInterrupts.
   No descriptor UnixProcesses opens reaches a later child.

   A Process has no finalizer: one dropped unwaited for stays a zombie,
   and its pipes stay open, as a descriptor dropped unclosed does.
   Whoever starts a process waits for it, and closes its pipes. *)

IMPORT SYSTEM, UnixErrors, UnixFiles;

CONST
  (* What a standard stream of the child is: SetInput, SetOutput,
     SetError *)
  inherit* = 0;   (* the caller's own (the default) *)
  null* = 1;      (* /dev/null: no input, output thrown away *)
  pipe* = 2;      (* a pipe, whose other end is the Process's in, out
                     or err *)
  toOutput* = 3;  (* SetError only: wherever standard output goes *)

  (* PLAN.md, "Halt codes" *)
  AssertArgument = 110; AssertCommand = 111; AssertWaited = 112;
  AssertProcess = 113;

  fromProcess = 4; (* standard input only: SetInputFrom *)
  fromFile = 5;    (* standard input only: SetInputFile *)

  (* what the C part's start failed at *)
  StepPipe = 1; StepFork = 2; StepDirectory = 4;
  NameLen = 256;

TYPE
  Arguments = POINTER TO ARRAY OF CHAR;

  (* A started program. in is the write end of its standard input's
     pipe, out and err the read ends of its output's and error's, -1
     for none. Once waited for, exited is TRUE if it exited, with its
     exit status in status, and FALSE if a signal ended it, with the
     signal in status. *)
  Process* = POINTER TO ProcessDesc;
  ProcessDesc* = RECORD
    pid-, in-, out-, err-: LONGINT;
    waited-, exited-: BOOLEAN;
    status-: INTEGER;
    name: ARRAY NameLen OF CHAR  (* the program, for err's text *)
  END;

  (* A program, its arguments, and its standard streams. *)
  Command* = POINTER TO CommandDesc;
  CommandDesc* = RECORD
    args: Arguments;      (* the program, then each argument, each
                             ended by 0X *)
    len, count: LONGINT;  (* bytes used in args, and strings *)
    in, out, err: INTEGER;
    from: Process;        (* fromProcess's: whose output is the input *)
    file: LONGINT;        (* fromFile's: the caller's descriptor *)
    nonBlocking: BOOLEAN;
    dir: Arguments        (* the child's directory, ending in 0X; NIL
                             for the caller's *)
  END;

VAR
  (* Signals for Signal: SIGINT, SIGTERM, SIGKILL *)
  interrupt-, terminate-, kill-: INTEGER;

PROCEDURE ["C", "UnixProcesses.-signal-value"] CSignalValue(which: SYSTEM.INT32): SYSTEM.INT32;
PROCEDURE ["C", "UnixProcesses.-start"] CStart(VAR args: ARRAY OF CHAR;
  len: SYSTEM.INT64; count, in, out, err, nonBlocking: SYSTEM.INT32;
  inFd: SYSTEM.INT64; VAR dir: ARRAY OF CHAR; VAR pid: SYSTEM.INT64; VAR fds: ARRAY OF SYSTEM.INT64;
  VAR step: SYSTEM.INT32): SYSTEM.INT32;
PROCEDURE ["C", "UnixProcesses.-wait"] CWait(pid: SYSTEM.INT64; noHang: SYSTEM.INT32;
  VAR done, exited, status: SYSTEM.INT32): SYSTEM.INT32;
PROCEDURE ["C", "UnixProcesses.-alive"] CAlive(pid: SYSTEM.INT64): SYSTEM.INT32;
PROCEDURE ["C", "UnixProcesses.-times"] CTimes(VAR user, sys: SYSTEM.INT64): SYSTEM.INT32;
PROCEDURE ["C", "UnixProcesses.-ignore-interrupts"] CIgnoreInterrupts;
PROCEDURE ["C", "UnixProcesses.-restore-interrupts"] CRestoreInterrupts;
PROCEDURE ["C", "UnixProcesses.-kill"] CKill(pid: SYSTEM.INT64;
  sig: SYSTEM.INT32): SYSTEM.INT32;

(* Appends s to what, as much of it as fits. *)
PROCEDURE Append(s: ARRAY OF CHAR; VAR what: ARRAY OF CHAR);
  VAR i, j: LONGINT;
BEGIN
  i := 0; WHILE what[i] # 0X DO INC(i) END;
  j := 0;
  WHILE (j < LEN(s)) & (s[j] # 0X) & (i < LEN(what) - 1) DO
    what[i] := s[j]; INC(i); INC(j)
  END;
  what[i] := 0X
END Append;

(* Adds s, and its 0X, to cmd's strings. *)
PROCEDURE AddString(cmd: Command; VAR s: ARRAY OF CHAR);
  VAR n, i: LONGINT; bigger: Arguments;
BEGIN
  n := 0; WHILE (n < LEN(s)) & (s[n] # 0X) DO INC(n) END;
  IF cmd.len + n + 1 > LEN(cmd.args^) THEN
    i := 2 * LEN(cmd.args^);
    WHILE cmd.len + n + 1 > i DO i := 2 * i END;
    NEW(bigger, i);
    FOR i := 0 TO cmd.len - 1 DO bigger[i] := cmd.args[i] END;
    cmd.args := bigger
  END;
  FOR i := 0 TO n - 1 DO cmd.args[cmd.len + i] := s[i] END;
  cmd.args[cmd.len + n] := 0X;
  INC(cmd.len, n + 1); INC(cmd.count)
END AddString;

(* A command to run program, with no arguments yet and every stream
   inherited. A program with no "/" is looked for on PATH. Halts for
   the empty name. *)
PROCEDURE NewCommand*(program: ARRAY OF CHAR): Command;
  VAR cmd: Command;
BEGIN
  ASSERT(program[0] # 0X, AssertCommand);
  NEW(cmd); NEW(cmd.args, 256); cmd.len := 0; cmd.count := 0;
  cmd.in := inherit; cmd.out := inherit; cmd.err := inherit; cmd.from := NIL;
  cmd.file := -1;
  cmd.nonBlocking := FALSE; cmd.dir := NIL;
  AddString(cmd, program);
  RETURN cmd
END NewCommand;

PROCEDURE CheckCommand(cmd: Command);
BEGIN ASSERT((cmd # NIL) & (cmd.count > 0), AssertCommand)
END CheckCommand;

(* Adds arg to cmd's arguments, as it is: no shell sees it. *)
PROCEDURE Add*(cmd: Command; arg: ARRAY OF CHAR);
BEGIN CheckCommand(cmd); AddString(cmd, arg)
END Add;

(* What the child's standard input is: inherit, null or pipe. *)
PROCEDURE SetInput*(cmd: Command; mode: INTEGER);
BEGIN
  CheckCommand(cmd); ASSERT((mode >= inherit) & (mode <= pipe), AssertArgument);
  cmd.in := mode; cmd.from := NIL
END SetInput;

(* The child's standard input is p's output, read directly, as the
   next command of a shell's pipeline reads it: p must have been
   started with its output a pipe (SetOutput(..., pipe)). A
   successful Start closes the caller's end, p.out becoming -1, so p's
   output goes to the child alone, and so the command can be started
   only once. The child reads it blocking, though p's pipes are
   non-blocking. Halts if p is NIL, or its out is closed. *)
PROCEDURE SetInputFrom*(cmd: Command; p: Process);
BEGIN
  CheckCommand(cmd); ASSERT(p # NIL, AssertProcess);
  ASSERT(p.out >= 0, AssertArgument);
  cmd.in := fromProcess; cmd.from := p
END SetInputFrom;

(* The child's standard input is fd, a descriptor the caller opened,
   such as a terminal's from OpenRead("/dev/tty"): the child gets its
   own copy, reading on from where the caller's offset is, and the
   caller keeps fd open, and closes it when done. Its flags are left
   as the caller has them. Halts if fd is negative. *)
PROCEDURE SetInputFile*(cmd: Command; fd: LONGINT);
BEGIN
  CheckCommand(cmd); ASSERT(fd >= 0, AssertArgument);
  cmd.in := fromFile; cmd.from := NIL; cmd.file := fd
END SetInputFile;

(* What the child's standard output is: inherit, null or pipe. *)
PROCEDURE SetOutput*(cmd: Command; mode: INTEGER);
BEGIN
  CheckCommand(cmd); ASSERT((mode >= inherit) & (mode <= pipe), AssertArgument);
  cmd.out := mode
END SetOutput;

(* What the child's standard error is: inherit, null, pipe or
   toOutput. *)
PROCEDURE SetError*(cmd: Command; mode: INTEGER);
BEGIN
  CheckCommand(cmd); ASSERT((mode >= inherit) & (mode <= toOutput), AssertArgument);
  cmd.err := mode
END SetError;

(* Whether the caller's ends of the pipes are non-blocking, for a
   program that waits on them through Tasks; blocking by default. *)
PROCEDURE SetNonBlockingPipes*(cmd: Command; on: BOOLEAN);
BEGIN CheckCommand(cmd); cmd.nonBlocking := on
END SetNonBlockingPipes;

(* The directory the child runs in: dir, or the caller's if dir is "",
   as at first. Taken from dir, as after a shell's cd: a relative path
   for the program, and anything relative in its arguments. A directory
   the child can't enter fails Start, with its errno (ENOENT, ENOTDIR,
   EACCES). *)
PROCEDURE SetDirectory*(cmd: Command; dir: ARRAY OF CHAR);
  VAR n, i: LONGINT;
BEGIN
  CheckCommand(cmd);
  n := 0; WHILE (n < LEN(dir)) & (dir[n] # 0X) DO INC(n) END;
  IF n = 0 THEN cmd.dir := NIL
  ELSE
    NEW(cmd.dir, n + 1);
    FOR i := 0 TO n - 1 DO cmd.dir[i] := dir[i] END;
    cmd.dir[n] := 0X
  END
END SetDirectory;

(* Starts cmd's program, as p: FALSE, with err and p NIL, if it can't,
   such as for a program not found (ENOENT) or not executable
   (EACCES). Halts if cmd's input is from a process whose out is
   closed (SetInputFrom). *)
PROCEDURE Start*(cmd: Command; VAR p: Process; VAR err: UnixErrors.Error): BOOLEAN;
  VAR r, step, nb: SYSTEM.INT32; pid, inFd: SYSTEM.INT64; fds: ARRAY 3 OF SYSTEM.INT64;
    what: ARRAY 2 * NameLen + 16 OF CHAR; none: ARRAY 1 OF CHAR;
BEGIN
  CheckCommand(cmd);
  IF cmd.nonBlocking THEN nb := 1 ELSE nb := 0 END;
  inFd := -1;
  IF cmd.in = fromProcess THEN
    ASSERT(cmd.from.out >= 0, AssertArgument); inFd := cmd.from.out
  ELSIF cmd.in = fromFile THEN inFd := cmd.file
  END;
  pid := 0; step := 0;
  none[0] := 0X;
  IF cmd.dir = NIL THEN
    r := CStart(cmd.args^, cmd.len, SYSTEM.VAL(SYSTEM.INT32, cmd.count),
      cmd.in, cmd.out, cmd.err, nb, inFd, none, pid, fds, step)
  ELSE
    r := CStart(cmd.args^, cmd.len, SYSTEM.VAL(SYSTEM.INT32, cmd.count),
      cmd.in, cmd.out, cmd.err, nb, inFd, cmd.dir^, pid, fds, step)
  END;
  IF r # 0 THEN
    p := NIL;
    what := "start ";
    Append(cmd.args^, what);
    IF step = StepPipe THEN Append(" (a pipe)", what)
    ELSIF step = StepFork THEN Append(" (fork)", what)
    ELSIF step = StepDirectory THEN Append(" in ", what); Append(cmd.dir^, what)
    END;
    UnixErrors.SetSystem(err, r, what);
    RETURN FALSE
  END;
  IF cmd.in = fromProcess THEN
    UnixFiles.Close(cmd.from.out); cmd.from.out := -1
  END;
  NEW(p);
  p.pid := SYSTEM.VAL(LONGINT, pid);
  p.in := SYSTEM.VAL(LONGINT, fds[0]); p.out := SYSTEM.VAL(LONGINT, fds[1]);
  p.err := SYSTEM.VAL(LONGINT, fds[2]);
  p.waited := FALSE; p.exited := FALSE; p.status := 0;
  COPY(cmd.args^, p.name);
  UnixErrors.Clear(err);
  RETURN TRUE
END Start;

(* Waits for p to end, then sets exited and status. Halts if p was
   already waited for. *)
PROCEDURE Wait*(p: Process; VAR err: UnixErrors.Error): BOOLEAN;
  VAR r, done, exited, status: SYSTEM.INT32; what: ARRAY NameLen + 16 OF CHAR;
BEGIN
  ASSERT(p # NIL, AssertProcess); ASSERT(~p.waited, AssertWaited);
  done := 0; exited := 0; status := 0;
  r := CWait(p.pid, 0, done, exited, status);
  IF r # 0 THEN
    what := "wait for "; Append(p.name, what);
    UnixErrors.SetSystem(err, r, what);
    RETURN FALSE
  END;
  p.waited := TRUE; p.exited := exited # 0; p.status := status;
  UnixErrors.Clear(err);
  RETURN TRUE
END Wait;

(* Whether p has ended, without waiting: done TRUE, and exited and
   status set as by Wait, if it has (p is then waited for); done FALSE
   if it is still running. A program with other work to do polls, and
   one with a time limit signals p once it runs out and then waits.
   Halts if p was already waited for. *)
PROCEDURE Poll*(p: Process; VAR done: BOOLEAN; VAR err: UnixErrors.Error): BOOLEAN;
  VAR r, d, exited, status: SYSTEM.INT32; what: ARRAY NameLen + 16 OF CHAR;
BEGIN
  ASSERT(p # NIL, AssertProcess); ASSERT(~p.waited, AssertWaited);
  d := 0; exited := 0; status := 0;
  r := CWait(p.pid, 1, d, exited, status);
  done := FALSE;
  IF r # 0 THEN
    what := "wait for "; Append(p.name, what);
    UnixErrors.SetSystem(err, r, what);
    RETURN FALSE
  END;
  IF d # 0 THEN
    done := TRUE; p.waited := TRUE; p.exited := exited # 0; p.status := status
  END;
  UnixErrors.Clear(err);
  RETURN TRUE
END Poll;

(* Whether a process pid exists, any process, not only one this program
   started: though it may be another user's, which this one may not
   signal; and a zombie, ended but not yet waited for by its parent,
   counts. Such as to tell whether the program that left a file named
   for its pid is still running. Halts for a pid of 0 or less, which
   name groups of processes. *)
PROCEDURE Alive*(pid: LONGINT): BOOLEAN;
BEGIN
  ASSERT(pid > 0, AssertArgument);
  RETURN CAlive(pid) # 0
END Alive;

(* The processor time this process has used so far, in microseconds:
   user in the program itself, sys in the system on its behalf; its
   children's not counted. For a program that times its own work, as
   poroff's hunt -m does, taking the difference of two calls. *)
PROCEDURE Times*(VAR user, sys: LONGINT; VAR err: UnixErrors.Error): BOOLEAN;
  VAR r: SYSTEM.INT32; u, s: SYSTEM.INT64;
BEGIN
  r := CTimes(u, s);
  IF r # 0 THEN
    user := 0; sys := 0;
    UnixErrors.SetSystem(err, r, "getrusage");
    RETURN FALSE
  END;
  user := SYSTEM.VAL(LONGINT, u); sys := SYSTEM.VAL(LONGINT, s);
  UnixErrors.Clear(err);
  RETURN TRUE
END Times;

(* Sends p the signal sig: interrupt, terminate or kill. Halts if p was
   already waited for, since its pid may now be another process's. *)
PROCEDURE Signal*(p: Process; sig: INTEGER; VAR err: UnixErrors.Error): BOOLEAN;
  VAR r: SYSTEM.INT32; what: ARRAY NameLen + 16 OF CHAR;
BEGIN
  ASSERT(p # NIL, AssertProcess); ASSERT(~p.waited, AssertWaited);
  ASSERT((sig = interrupt) OR (sig = terminate) OR (sig = kill), AssertArgument);
  r := CKill(p.pid, sig);
  IF r # 0 THEN
    what := "signal "; Append(p.name, what);
    UnixErrors.SetSystem(err, r, what);
    RETURN FALSE
  END;
  UnixErrors.Clear(err);
  RETURN TRUE
END Signal;

(* Ignores SIGINT and SIGQUIT in this process, keeping what they did,
   while it waits for a child that has the terminal, such as an editor,
   so a ^C or ^\ typed there ends the child alone, as system(3) does.
   A child started meanwhile gets them as they were. A second call
   before RestoreInterrupts does nothing. *)
PROCEDURE IgnoreInterrupts*;
BEGIN CIgnoreInterrupts
END IgnoreInterrupts;

(* Gives SIGINT and SIGQUIT back what they did before IgnoreInterrupts;
   nothing if they aren't being ignored by it. *)
PROCEDURE RestoreInterrupts*;
BEGIN CRestoreInterrupts
END RestoreInterrupts;

(* Closes p's in, if open, so the child reads the end of its input. *)
PROCEDURE CloseInput*(p: Process);
BEGIN
  ASSERT(p # NIL, AssertProcess);
  IF p.in >= 0 THEN UnixFiles.Close(p.in); p.in := -1 END
END CloseInput;

(* Closes whichever of p's pipes are still open. It neither waits for
   p nor ends it. *)
PROCEDURE Close*(p: Process);
BEGIN
  ASSERT(p # NIL, AssertProcess);
  CloseInput(p);
  IF p.out >= 0 THEN UnixFiles.Close(p.out); p.out := -1 END;
  IF p.err >= 0 THEN UnixFiles.Close(p.err); p.err := -1 END
END Close;

BEGIN
  interrupt := CSignalValue(0); terminate := CSignalValue(1); kill := CSignalValue(2)
END UnixProcesses.
