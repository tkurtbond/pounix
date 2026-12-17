MODULE TestProcesses; (* UnixProcesses, running sh, cat, sleep and true *)

IMPORT SYSTEM, Platform, UnixErrors, UnixFiles, UnixProcesses, Check;

CONST
  (* SIGPIPE and SIG_IGN, the same on Linux and the BSDs: for this test
     only, to ignore SIGPIPE as a server does *)
  SIGPIPE = 13; SIGIGN = 1;
  SIGINT = 2; SIGQUIT = 3;

VAR
  err: UnixErrors.Error;
  cmd: UnixProcesses.Command;
  p, q, r: UnixProcesses.Process;
  text, expected: ARRAY 256 OF CHAR;
  quote, nl: ARRAY 2 OF CHAR;
  n, t0, fd, count, pid, i: LONGINT;
  ok, ready, done: BOOLEAN;
  fds: ARRAY 3 OF LONGINT;
  readyAll: ARRAY 3 OF BOOLEAN;
  before, after: SYSTEM.ADDRESS;
  user0, sys0, user1, sys1, spin: LONGINT;
  big: POINTER TO ARRAY OF CHAR;

PROCEDURE ["C", "signal"] CSignal(sig: SYSTEM.INT32; handler: SYSTEM.ADDRESS): SYSTEM.ADDRESS;

(* Appends s to t. *)
PROCEDURE Append(s: ARRAY OF CHAR; VAR t: ARRAY OF CHAR);
  VAR i, j: LONGINT;
BEGIN
  i := 0; WHILE t[i] # 0X DO INC(i) END;
  j := 0; WHILE s[j] # 0X DO t[i] := s[j]; INC(i); INC(j) END;
  t[i] := 0X
END Append;

(* Everything fd gives until its end, as text. *)
PROCEDURE ReadAll(fd: LONGINT; VAR t: ARRAY OF CHAR): BOOLEAN;
  VAR pos, got: LONGINT; e: UnixErrors.Error;
BEGIN
  pos := 0;
  REPEAT
    IF ~UnixFiles.Read(fd, t, pos, LEN(t) - 1 - pos, got, e) THEN t[pos] := 0X; RETURN FALSE END;
    INC(pos, got)
  UNTIL (got = 0) OR (pos = LEN(t) - 1);
  t[pos] := 0X;
  RETURN TRUE
END ReadAll;

(* Runs cmd and waits for it: whether it ran. *)
PROCEDURE Run(cmd: UnixProcesses.Command; VAR p: UnixProcesses.Process): BOOLEAN;
  VAR e: UnixErrors.Error;
BEGIN RETURN UnixProcesses.Start(cmd, p, e) & UnixProcesses.Wait(p, e)
END Run;

(* A command running sh -c script. *)
PROCEDURE Sh(script: ARRAY OF CHAR): UnixProcesses.Command;
  VAR c: UnixProcesses.Command;
BEGIN
  c := UnixProcesses.NewCommand("sh"); UnixProcesses.Add(c, "-c"); UnixProcesses.Add(c, script);
  RETURN c
END Sh;

(* Whether a child process has descriptor fd open: the shell's
   redirection from it fails if not, on Linux and the BSDs alike, which
   don't all have /proc/self/fd. *)
PROCEDURE ChildHas(fd: LONGINT): BOOLEAN;
  VAR c: UnixProcesses.Command; r: UnixProcesses.Process; path: ARRAY 64 OF CHAR;
    digits: ARRAY 24 OF CHAR; i, j: LONGINT;
BEGIN
  i := 0; REPEAT digits[i] := CHR(ORD("0") + fd MOD 10); fd := fd DIV 10; INC(i) UNTIL fd = 0;
  path := "true 2>/dev/null <&"; j := 0; WHILE path[j] # 0X DO INC(j) END;
  WHILE i > 0 DO DEC(i); path[j] := digits[i]; INC(j) END;
  path[j] := 0X;
  c := UnixProcesses.NewCommand("sh"); UnixProcesses.Add(c, "-c"); UnixProcesses.Add(c, path);
  RETURN Run(c, r) & r.exited & (r.status = 0)
END ChildHas;

BEGIN
  IF CSignal(SIGPIPE, SIGIGN) = 0 THEN END;

  (* exit status *)
  Check.Check(Run(UnixProcesses.NewCommand("true"), p) & p.waited & p.exited & (p.status = 0)
    & (p.in = -1) & (p.out = -1) & (p.err = -1),
    "true: exits 0, no pipes");
  Check.Check(Run(Sh("exit 7"), p) & p.exited & (p.status = 7), "sh -c 'exit 7': exits 7");

  (* a program that can't be run *)
  Check.Check(~UnixProcesses.Start(UnixProcesses.NewCommand("pounix-no-such-program"), p, err)
    & (p = NIL) & (err.code = UnixErrors.ENOENT)
    & (err.text = "start pounix-no-such-program: No such file or directory"),
    "Start: a program not on PATH, ENOENT");
  ok := Platform.System("mkdir -p ../build/test/processes && printf 'exit 0\n' > ../build/test/processes/not-executable && chmod 644 ../build/test/processes/not-executable") = 0;
  Check.Check(ok & ~UnixProcesses.Start(UnixProcesses.NewCommand("../build/test/processes/not-executable"), p, err)
    & (err.code = UnixErrors.EACCES),
    "Start: a file not executable, EACCES");

  (* arguments reach the child unchanged *)
  cmd := Sh('printf "%s|" "$@"');
  UnixProcesses.Add(cmd, "sh"); UnixProcesses.Add(cmd, "a b"); UnixProcesses.Add(cmd, "it's");
  quote[0] := 22X; quote[1] := 0X;
  expected := "x"; Append(quote, expected); Append("y", expected);
  UnixProcesses.Add(cmd, expected); UnixProcesses.Add(cmd, "$HOME"); UnixProcesses.Add(cmd, "");
  UnixProcesses.Add(cmd, "*");
  UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  expected := "a b|it's|x"; Append(quote, expected); Append("y|$HOME||*|", expected);
  Check.Check(UnixProcesses.Start(cmd, p, err) & (p.out >= 0) & ReadAll(p.out, text)
    & UnixProcesses.Wait(p, err) & p.exited & (p.status = 0) & (text = expected),
    "arguments with spaces, quotes, $, *, and empty, unchanged");
  UnixProcesses.Close(p);
  Check.Check(p.out = -1, "Close: out closed");

  (* pipes both ways *)
  cmd := UnixProcesses.NewCommand("cat");
  UnixProcesses.SetInput(cmd, UnixProcesses.pipe); UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  text := "hello, cat";
  Check.Check(UnixProcesses.Start(cmd, p, err) & (p.in >= 0) & (p.out >= 0) & (p.err = -1)
    & UnixFiles.Write(p.in, text, 0, 10, n, err) & (n = 10),
    "cat: write to its input");
  Check.Check(ChildHas(0) & ~ChildHas(p.in) & ~ChildHas(p.out),
    "a later child has none of an earlier one's pipes");
  UnixProcesses.CloseInput(p);
  Check.Check((p.in = -1) & ReadAll(p.out, text) & (text = "hello, cat")
    & UnixProcesses.Wait(p, err) & p.exited & (p.status = 0),
    "cat: after CloseInput, its output and exit 0");
  UnixProcesses.Close(p);

  (* /dev/null, and toOutput *)
  cmd := UnixProcesses.NewCommand("cat");
  UnixProcesses.SetInput(cmd, UnixProcesses.null); UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  Check.Check(UnixProcesses.Start(cmd, p, err) & ReadAll(p.out, text) & (text = "")
    & UnixProcesses.Wait(p, err) & p.exited & (p.status = 0),
    "null input: cat reads nothing");
  UnixProcesses.Close(p);
  cmd := Sh("echo out; echo err >&2"); nl[0] := 0AX; nl[1] := 0X;
  expected := "out"; Append(nl, expected); Append("err", expected); Append(nl, expected);
  UnixProcesses.SetOutput(cmd, UnixProcesses.pipe); UnixProcesses.SetError(cmd, UnixProcesses.toOutput);
  Check.Check(UnixProcesses.Start(cmd, p, err) & (p.err = -1) & ReadAll(p.out, text)
    & (text = expected) & UnixProcesses.Wait(p, err),
    "toOutput: standard error to the output's pipe");
  UnixProcesses.Close(p);
  cmd := Sh("echo err >&2"); expected := "err"; Append(nl, expected);
  UnixProcesses.SetOutput(cmd, UnixProcesses.null); UnixProcesses.SetError(cmd, UnixProcesses.pipe);
  Check.Check(UnixProcesses.Start(cmd, p, err) & (p.out = -1) & (p.err >= 0) & ReadAll(p.err, text)
    & (text = expected) & UnixProcesses.Wait(p, err),
    "error to a pipe of its own");
  UnixProcesses.Close(p);

  (* non-blocking pipes *)
  cmd := UnixProcesses.NewCommand("cat");
  UnixProcesses.SetInput(cmd, UnixProcesses.pipe); UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  UnixProcesses.SetNonBlockingPipes(cmd, TRUE);
  Check.Check(UnixProcesses.Start(cmd, p, err) & ~UnixFiles.Read(p.out, text, 0, 10, n, err)
    & (err.code = UnixErrors.EAGAIN),
    "SetNonBlockingPipes: nothing to read yet, EAGAIN");
  UnixProcesses.CloseInput(p);
  Check.Check(UnixProcesses.Wait(p, err) & p.exited & (p.status = 0), "and cat ends");
  UnixProcesses.Close(p);

  (* WaitReadable, on cat's output: nothing yet, then a line, then the
     end, and a descriptor not open *)
  cmd := UnixProcesses.NewCommand("cat");
  UnixProcesses.SetInput(cmd, UnixProcesses.pipe); UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  ok := UnixProcesses.Start(cmd, p, err);
  t0 := Platform.Time();
  Check.Check(ok & UnixFiles.WaitReadable(p.out, 300, ready, err) & ~ready
    & (Platform.Time() - t0 >= 290),
    "WaitReadable: nothing to read, not ready after 300 ms");
  text := "line"; Append(nl, text);
  t0 := Platform.Time();
  Check.Check(ok & UnixFiles.Write(p.in, text, 0, 5, n, err) & (n = 5)
    & UnixFiles.WaitReadable(p.out, 10000, ready, err) & ready & (Platform.Time() - t0 < 5000)
    & UnixFiles.Read(p.out, expected, 0, 5, n, err) & (n = 5),
    "WaitReadable: ready once cat writes, without waiting out the time");
  UnixProcesses.CloseInput(p);
  Check.Check(ok & UnixFiles.WaitReadable(p.out, 10000, ready, err) & ready
    & UnixFiles.Read(p.out, expected, 0, 5, n, err) & (n = 0),
    "WaitReadable: ready at the end of the pipe, which reads 0");
  fd := p.out;
  Check.Check(ok & UnixProcesses.Wait(p, err) & p.exited & (p.status = 0), "and cat ends");
  UnixProcesses.Close(p);
  Check.Check(~UnixFiles.WaitReadable(fd, 0, ready, err) & (err.code # 0) & ~ready,
    "WaitReadable: a descriptor not open fails");

  (* signals *)
  cmd := UnixProcesses.NewCommand("sleep"); UnixProcesses.Add(cmd, "30");
  Check.Check(UnixProcesses.Start(cmd, p, err) & UnixProcesses.Signal(p, UnixProcesses.terminate, err)
    & UnixProcesses.Wait(p, err) & ~p.exited & (p.status = UnixProcesses.terminate),
    "Signal terminate: sleep ends by SIGTERM");
  cmd := UnixProcesses.NewCommand("sleep"); UnixProcesses.Add(cmd, "30");
  Check.Check(UnixProcesses.Start(cmd, q, err) & UnixProcesses.Signal(q, UnixProcesses.kill, err)
    & UnixProcesses.Wait(q, err) & ~q.exited & (q.status = UnixProcesses.kill),
    "Signal kill: sleep ends by SIGKILL");

  (* IgnoreInterrupts and RestoreInterrupts: SIGINT and SIGQUIT sent
     to this process do nothing, a child started meanwhile has them at
     their defaults, and they are given back as they were (each looked
     at by setting it to SIG_IGN and back) *)
  before := CSignal(SIGINT, SIGIGN); IF CSignal(SIGINT, before) = 0 THEN END;
  UnixProcesses.IgnoreInterrupts; UnixProcesses.IgnoreInterrupts;
  Check.Check(Run(Sh("kill -INT $PPID && kill -QUIT $PPID"), p) & p.exited & (p.status = 0),
    "IgnoreInterrupts: SIGINT and SIGQUIT to this process do nothing");
  (* sleep, not sh, which on OpenBSD exits 130 on SIGINT *)
  cmd := UnixProcesses.NewCommand("sleep"); UnixProcesses.Add(cmd, "30");
  Check.Check(UnixProcesses.Start(cmd, p, err) & UnixProcesses.Signal(p, UnixProcesses.interrupt, err)
    & UnixProcesses.Wait(p, err) & ~p.exited & (p.status = UnixProcesses.interrupt),
    "IgnoreInterrupts: a child ends by SIGINT");
  after := CSignal(SIGQUIT, SIGIGN);
  Check.Check(after = SIGIGN, "IgnoreInterrupts: SIGQUIT ignored");
  UnixProcesses.RestoreInterrupts; UnixProcesses.RestoreInterrupts;
  after := CSignal(SIGINT, SIGIGN); IF CSignal(SIGINT, after) = 0 THEN END;
  Check.Check(after = before, "RestoreInterrupts: SIGINT as it was");
  after := CSignal(SIGQUIT, SIGIGN); IF CSignal(SIGQUIT, after) = 0 THEN END;
  Check.Check(after # SIGIGN, "RestoreInterrupts: SIGQUIT no longer ignored");

  (* SetDirectory: pwd in /, a relative program taken from the
     directory, and back to the caller's *)
  cmd := UnixProcesses.NewCommand("pwd"); UnixProcesses.SetDirectory(cmd, "/");
  UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  expected := "/"; Append(nl, expected);
  Check.Check(UnixProcesses.Start(cmd, p, err) & ReadAll(p.out, text) & (text = expected)
    & UnixProcesses.Wait(p, err) & p.exited & (p.status = 0),
    "SetDirectory: pwd in /");
  UnixProcesses.Close(p);
  ok := Platform.System("printf '#!/bin/sh\necho here\n' > ../build/test/processes/here.sh && chmod 755 ../build/test/processes/here.sh") = 0;
  cmd := UnixProcesses.NewCommand("./here.sh");
  UnixProcesses.SetDirectory(cmd, "../build/test/processes");
  UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  expected := "here"; Append(nl, expected);
  Check.Check(ok & UnixProcesses.Start(cmd, p, err) & ReadAll(p.out, text) & (text = expected)
    & UnixProcesses.Wait(p, err) & p.exited & (p.status = 0),
    "SetDirectory: a relative program, from the directory");
  UnixProcesses.Close(p);
  cmd := UnixProcesses.NewCommand("pwd"); UnixProcesses.SetDirectory(cmd, "/");
  UnixProcesses.SetDirectory(cmd, ""); UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  ok := UnixFiles.CurrentDirectory(expected, err); Append(nl, expected);
  Check.Check(ok & UnixProcesses.Start(cmd, p, err) & ReadAll(p.out, text) & UnixProcesses.Wait(p, err)
    & (text = expected),
    "SetDirectory: the caller's again, given an empty name");
  UnixProcesses.Close(p);
  cmd := UnixProcesses.NewCommand("pwd"); UnixProcesses.SetDirectory(cmd, "../build/test/nowhere");
  Check.Check(~UnixProcesses.Start(cmd, p, err) & (p = NIL) & (err.code = UnixErrors.ENOENT)
    & (err.text = "start pwd in ../build/test/nowhere: No such file or directory"),
    "SetDirectory: a directory that doesn't exist fails Start, ENOENT");
  cmd := UnixProcesses.NewCommand("pwd"); UnixProcesses.SetDirectory(cmd, "../build/test/processes/here.sh");
  Check.Check(~UnixProcesses.Start(cmd, p, err) & (err.code = UnixErrors.ENOTDIR),
    "SetDirectory: a file, ENOTDIR");

  (* Poll and Alive *)
  cmd := UnixProcesses.NewCommand("sleep"); UnixProcesses.Add(cmd, "30");
  ok := UnixProcesses.Start(cmd, p, err);
  Check.Check(ok & UnixProcesses.Poll(p, done, err) & ~done & ~p.waited & UnixProcesses.Alive(p.pid),
    "Poll: sleep still running, Alive");
  pid := p.pid;
  ok := ok & UnixProcesses.Signal(p, UnixProcesses.kill, err);
  done := FALSE; i := 0;
  WHILE ok & ~done & (i < 1000) DO
    ok := UnixProcesses.Poll(p, done, err); IF ~done THEN Platform.Delay(10) END; INC(i)
  END;
  Check.Check(ok & done & p.waited & ~p.exited & (p.status = UnixProcesses.kill),
    "Poll: done once killed, as Wait would say");
  Check.Check(~UnixProcesses.Alive(pid), "Alive: not once waited for");
  cmd := Sh("exit 3");
  ok := UnixProcesses.Start(cmd, p, err);
  done := FALSE; i := 0;
  WHILE ok & ~done & (i < 1000) DO
    ok := UnixProcesses.Poll(p, done, err); IF ~done THEN Platform.Delay(10) END; INC(i)
  END;
  Check.Check(ok & done & p.exited & (p.status = 3), "Poll: an exit status");
  cmd := UnixProcesses.NewCommand("true");
  ok := UnixProcesses.Start(cmd, p, err);
  Platform.Delay(200);
  Check.Check(ok & UnixProcesses.Alive(p.pid), "Alive: a zombie, ended but not waited for");
  ok := UnixProcesses.Wait(p, err);
  Check.Check(UnixProcesses.Alive(Platform.PID) & UnixProcesses.Alive(1),
    "Alive: this process, and init, another user's");

  (* WaitAny, on a child's output and error *)
  cmd := Sh("while read l; do case $l in o*) echo $l;; e*) echo $l >&2;; esac; done");
  UnixProcesses.SetInput(cmd, UnixProcesses.pipe); UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  UnixProcesses.SetError(cmd, UnixProcesses.pipe);
  ok := UnixProcesses.Start(cmd, p, err);
  fds[0] := p.out; fds[1] := p.err; fds[2] := -1;
  t0 := Platform.Time();
  Check.Check(ok & UnixFiles.WaitAny(fds, 3, 300, readyAll, count, err) & (count = 0)
    & ~readyAll[0] & ~readyAll[1] & ~readyAll[2] & (Platform.Time() - t0 >= 290),
    "WaitAny: nothing to read, none ready after 300 ms");
  text := "e1"; Append(nl, text);
  t0 := Platform.Time();
  Check.Check(ok & UnixFiles.Write(p.in, text, 0, 3, n, err)
    & UnixFiles.WaitAny(fds, 3, 10000, readyAll, count, err) & (count = 1)
    & ~readyAll[0] & readyAll[1] & ~readyAll[2] & (Platform.Time() - t0 < 5000)
    & UnixFiles.Read(p.err, expected, 0, 3, n, err) & (n = 3),
    "WaitAny: error ready, not output, at once");
  text := "o1"; Append(nl, text);
  Check.Check(ok & UnixFiles.Write(p.in, text, 0, 3, n, err)
    & UnixFiles.WaitAny(fds, 3, -1, readyAll, count, err) & (count = 1)
    & readyAll[0] & ~readyAll[1] & UnixFiles.Read(p.out, expected, 0, 3, n, err) & (n = 3),
    "WaitAny without a time limit: output ready, not error");
  (* waited for first: the pipes close as sh exits, one after the
     other, and poll may wake between (OpenBSD did) *)
  UnixProcesses.CloseInput(p);
  Check.Check(ok & UnixProcesses.Wait(p, err) & p.exited & (p.status = 0), "and sh ends");
  Check.Check(ok & UnixFiles.WaitAny(fds, 2, 10000, readyAll, count, err) & (count = 2)
    & readyAll[0] & readyAll[1],
    "WaitAny: both ready at their ends");
  UnixProcesses.Close(p);
  Check.Check(~UnixFiles.WaitAny(fds, 2, 0, readyAll, count, err) & (err.code # 0)
    & (count = 0) & ~readyAll[0] & ~readyAll[1],
    "WaitAny: a descriptor not open fails");
  Check.Check(UnixFiles.WaitAny(fds, 0, 0, readyAll, count, err) & (count = 0),
    "WaitAny: none to wait on");

  (* SetInputFrom: printf | sort | cat, each reading the one before's
     output directly, the caller's ends closed as each starts *)
  cmd := Sh("printf 'b\na\n'"); UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  ok := UnixProcesses.Start(cmd, p, err);
  cmd := UnixProcesses.NewCommand("sort"); UnixProcesses.SetInputFrom(cmd, p);
  UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  ok := ok & UnixProcesses.Start(cmd, q, err) & (p.out = -1) & (q.out >= 0);
  Check.Check(ok, "SetInputFrom: sort started, printf's output closed here");
  cmd := UnixProcesses.NewCommand("cat"); UnixProcesses.SetInputFrom(cmd, q);
  UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  expected := "a"; Append(nl, expected); Append("b", expected); Append(nl, expected);
  Check.Check(ok & UnixProcesses.Start(cmd, r, err) & (q.out = -1) & ~ChildHas(r.out)
    & ReadAll(r.out, text) & (text = expected)
    & UnixProcesses.Wait(p, err) & p.exited & (p.status = 0)
    & UnixProcesses.Wait(q, err) & q.exited & (q.status = 0)
    & UnixProcesses.Wait(r, err) & r.exited & (r.status = 0),
    "SetInputFrom: printf | sort | cat gives a, b, each exiting 0");
  UnixProcesses.Close(p); UnixProcesses.Close(q); UnixProcesses.Close(r);
  (* an earlier child's non-blocking pipe is read blocking: cat, given
     nothing yet, would fail with EAGAIN *)
  cmd := Sh("sleep 1; echo late"); UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  UnixProcesses.SetNonBlockingPipes(cmd, TRUE);
  ok := UnixProcesses.Start(cmd, p, err);
  cmd := UnixProcesses.NewCommand("cat"); UnixProcesses.SetInputFrom(cmd, p);
  UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  expected := "late"; Append(nl, expected);
  Check.Check(ok & UnixProcesses.Start(cmd, q, err) & ReadAll(q.out, text) & (text = expected)
    & UnixProcesses.Wait(q, err) & q.exited & (q.status = 0)
    & UnixProcesses.Wait(p, err) & p.exited & (p.status = 0),
    "SetInputFrom: a non-blocking pipe read blocking");
  UnixProcesses.Close(p); UnixProcesses.Close(q);
  (* a Start that fails leaves the earlier's output open *)
  cmd := Sh("echo kept"); UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  ok := UnixProcesses.Start(cmd, p, err);
  cmd := UnixProcesses.NewCommand("pounix-no-such-program"); UnixProcesses.SetInputFrom(cmd, p);
  expected := "kept"; Append(nl, expected);
  Check.Check(ok & ~UnixProcesses.Start(cmd, q, err) & (err.code = UnixErrors.ENOENT)
    & (p.out >= 0) & ReadAll(p.out, text) & (text = expected)
    & UnixProcesses.Wait(p, err),
    "SetInputFrom: a failed Start leaves the output to the caller");
  UnixProcesses.Close(p);

  (* SetInputFile: a file the caller opened and has read a line of,
     which the child reads on from, the caller's descriptor kept *)
  ok := Run(Sh("printf 'one\ntwo\n' > ../build/test/inputfile"), p)
    & UnixFiles.OpenRead("../build/test/inputfile", {}, fd, err)
    & UnixFiles.Read(fd, text, 0, 4, n, err) & (n = 4);
  cmd := UnixProcesses.NewCommand("cat"); UnixProcesses.SetInputFile(cmd, fd);
  UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  expected := "two"; Append(nl, expected);
  Check.Check(ok & UnixProcesses.Start(cmd, q, err) & ReadAll(q.out, text) & (text = expected)
    & UnixProcesses.Wait(q, err) & q.exited & (q.status = 0)
    & UnixFiles.Read(fd, text, 0, 4, n, err) & (n = 0),
    "SetInputFile: the child reads on from the caller's file, which stays open");
  UnixProcesses.Close(q); UnixFiles.Close(fd);
  (* SetInput takes it back *)
  ok := UnixFiles.OpenRead("../build/test/inputfile", {}, fd, err);
  cmd := UnixProcesses.NewCommand("cat"); UnixProcesses.SetInputFile(cmd, fd);
  UnixProcesses.SetInput(cmd, UnixProcesses.null);
  UnixProcesses.SetOutput(cmd, UnixProcesses.pipe);
  Check.Check(ok & UnixProcesses.Start(cmd, q, err) & ReadAll(q.out, text) & (text = "")
    & UnixProcesses.Wait(q, err) & q.exited & (q.status = 0),
    "SetInputFile: SetInput takes it back");
  UnixProcesses.Close(q); UnixFiles.Close(fd);

  (* SIGPIPE, ignored here, is the default in the child: sh can't
     change a signal ignored on entry, so it survives if not *)
  Check.Check(Run(Sh("kill -PIPE $$; exit 0"), p) & ~p.exited & (p.status = SIGPIPE),
    "the child has SIGPIPE at its default, though ignored here");

  (* Times: user time grows while this process computes, and system
     time while the system works for it (reads of /dev/zero, which the
     kernel fills); each for at most five seconds of the clock *)
  ok := UnixProcesses.Times(user0, sys0, err);
  Check.Check(ok & (user0 >= 0) & (sys0 >= 0) & (err.code = 0), "Times: this process's");
  t0 := Platform.Time(); spin := 0;
  REPEAT
    FOR i := 1 TO 1000000 DO spin := (spin * 31 + i) MOD 1000003 END;
    ok := UnixProcesses.Times(user1, sys1, err)
  UNTIL ~ok OR (user1 - user0 >= 20000) OR (Platform.Time() - t0 > 5000);
  Check.Check(ok & (user1 - user0 >= 20000) & (sys1 >= sys0)
    & (user1 - user0 > sys1 - sys0) & (spin >= 0),
    "Times: user time grows while computing, more than system time");
  NEW(big, 1000000);
  ok := UnixFiles.OpenRead("/dev/zero", {}, fd, err);
  user0 := user1; sys0 := sys1; t0 := Platform.Time();
  REPEAT
    ok := ok & UnixFiles.Read(fd, big^, 0, LEN(big^), n, err)
      & UnixProcesses.Times(user1, sys1, err)
  UNTIL ~ok OR (sys1 - sys0 >= 20000) OR (Platform.Time() - t0 > 5000);
  UnixFiles.Close(fd);
  (* not compared with the user time: under valgrind its own work on
     each read counts as this process's user time, and the check
     above already tells the two apart *)
  Check.Check(ok & (sys1 - sys0 >= 20000) & (user1 >= user0),
    "Times: system time grows while the system reads for it");

  Check.Summary
END TestProcesses.
