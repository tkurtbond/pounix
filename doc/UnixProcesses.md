# UnixProcesses: Programs run as child processes

<!-- Made by doc/mkref.py from UnixProcesses.Mod; edit the source, then make doc. -->

Runs a program with its arguments as a list, with no shell between, so nothing in them needs quoting; each of its standard streams inherited, /dev/null, a pipe to the caller, or, for standard input, an earlier child's output, as a shell's pipeline joins them; in the caller's directory or another. A program that can't be run fails Start with its errno, not a child exiting 127.

For example:

```
cmd := UnixProcesses.NewCommand("openssl");
UnixProcesses.Add(cmd, "req"); UnixProcesses.Add(cmd, "-new");
UnixProcesses.SetOutput(cmd, UnixProcesses.null);
IF UnixProcesses.Start(cmd, p, err) & UnixProcesses.Wait(p, err)
  & p.exited & (p.status = 0) THEN ...
```

The child gets SIGPIPE back at its default, though the caller may ignore it (posockets' Sockets.IgnoreBrokenPipe), and an empty signal mask, and SIGINT and SIGQUIT as they were before IgnoreInterrupts. No descriptor UnixProcesses opens reaches a later child.

A Process has no finalizer: one dropped unwaited for stays a zombie, and its pipes stay open, as a descriptor dropped unclosed does. Whoever starts a process waits for it, and closes its pipes.

## Constants

```oberon
inherit* = 0;   (* the caller's own (the default) *)
null* = 1;      (* /dev/null: no input, output thrown away *)
pipe* = 2;      (* a pipe, whose other end is the Process's in, out
                   or err *)
toOutput* = 3;  (* SetError only: wherever standard output goes *)
```

What a standard stream of the child is: SetInput, SetOutput, SetError

## Types

```oberon
Process* = POINTER TO ProcessDesc;
ProcessDesc* = RECORD
  pid-, in-, out-, err-: LONGINT;
  waited-, exited-: BOOLEAN;
  status-: INTEGER;
END;
```

A started program. in is the write end of its standard input's pipe, out and err the read ends of its output's and error's, -1 for none. Once waited for, exited is TRUE if it exited, with its exit status in status, and FALSE if a signal ended it, with the signal in status.

```oberon
Command* = POINTER TO CommandDesc;
CommandDesc* = RECORD
END;
```

A program, its arguments, and its standard streams.

## Variables

```oberon
interrupt-, terminate-, kill-: INTEGER;
```

Signals for Signal: SIGINT, SIGTERM, SIGKILL

## Procedures

#### NewCommand

```oberon
PROCEDURE NewCommand*(program: ARRAY OF CHAR): Command;
```

A command to run program, with no arguments yet and every stream inherited. A program with no "/" is looked for on PATH. Halts for the empty name.

#### Add

```oberon
PROCEDURE Add*(cmd: Command; arg: ARRAY OF CHAR);
```

Adds arg to cmd's arguments, as it is: no shell sees it.

#### SetInput

```oberon
PROCEDURE SetInput*(cmd: Command; mode: INTEGER);
```

What the child's standard input is: inherit, null or pipe.

#### SetInputFrom

```oberon
PROCEDURE SetInputFrom*(cmd: Command; p: Process);
```

The child's standard input is p's output, read directly, as the next command of a shell's pipeline reads it: p must have been started with its output a pipe (SetOutput(..., pipe)). A successful Start closes the caller's end, p.out becoming -1, so p's output goes to the child alone, and so the command can be started only once. The child reads it blocking, though p's pipes are non-blocking. Halts if p is NIL, or its out is closed.

#### SetInputFile

```oberon
PROCEDURE SetInputFile*(cmd: Command; fd: LONGINT);
```

The child's standard input is fd, a descriptor the caller opened, such as a terminal's from OpenRead("/dev/tty"): the child gets its own copy, reading on from where the caller's offset is, and the caller keeps fd open, and closes it when done. Its flags are left as the caller has them. Halts if fd is negative.

#### SetOutput

```oberon
PROCEDURE SetOutput*(cmd: Command; mode: INTEGER);
```

What the child's standard output is: inherit, null or pipe.

#### SetError

```oberon
PROCEDURE SetError*(cmd: Command; mode: INTEGER);
```

What the child's standard error is: inherit, null, pipe or toOutput.

#### SetNonBlockingPipes

```oberon
PROCEDURE SetNonBlockingPipes*(cmd: Command; on: BOOLEAN);
```

Whether the caller's ends of the pipes are non-blocking, for a program that waits on them through Tasks; blocking by default.

#### SetDirectory

```oberon
PROCEDURE SetDirectory*(cmd: Command; dir: ARRAY OF CHAR);
```

The directory the child runs in: dir, or the caller's if dir is "", as at first. Taken from dir, as after a shell's cd: a relative path for the program, and anything relative in its arguments. A directory the child can't enter fails Start, with its errno (ENOENT, ENOTDIR, EACCES).

#### Start

```oberon
PROCEDURE Start*(cmd: Command; VAR p: Process; VAR err: UnixErrors.Error): BOOLEAN;
```

Starts cmd's program, as p: FALSE, with err and p NIL, if it can't, such as for a program not found (ENOENT) or not executable (EACCES). Halts if cmd's input is from a process whose out is closed (SetInputFrom).

#### Wait

```oberon
PROCEDURE Wait*(p: Process; VAR err: UnixErrors.Error): BOOLEAN;
```

Waits for p to end, then sets exited and status. Halts if p was already waited for.

#### Poll

```oberon
PROCEDURE Poll*(p: Process; VAR done: BOOLEAN; VAR err: UnixErrors.Error): BOOLEAN;
```

Whether p has ended, without waiting: done TRUE, and exited and status set as by Wait, if it has (p is then waited for); done FALSE if it is still running. A program with other work to do polls, and one with a time limit signals p once it runs out and then waits. Halts if p was already waited for.

#### Alive

```oberon
PROCEDURE Alive*(pid: LONGINT): BOOLEAN;
```

Whether a process pid exists, any process, not only one this program started: though it may be another user's, which this one may not signal; and a zombie, ended but not yet waited for by its parent, counts. Such as to tell whether the program that left a file named for its pid is still running. Halts for a pid of 0 or less, which name groups of processes.

#### Times

```oberon
PROCEDURE Times*(VAR user, sys: LONGINT; VAR err: UnixErrors.Error): BOOLEAN;
```

The processor time this process has used so far, in microseconds: user in the program itself, sys in the system on its behalf; its children's not counted. For a program that times its own work, as poroff's hunt -m does, taking the difference of two calls.

#### Signal

```oberon
PROCEDURE Signal*(p: Process; sig: INTEGER; VAR err: UnixErrors.Error): BOOLEAN;
```

Sends p the signal sig: interrupt, terminate or kill. Halts if p was already waited for, since its pid may now be another process's.

#### IgnoreInterrupts

```oberon
PROCEDURE IgnoreInterrupts*;
```

Ignores SIGINT and SIGQUIT in this process, keeping what they did, while it waits for a child that has the terminal, such as an editor, so a ^C or ^\ typed there ends the child alone, as system(3) does. A child started meanwhile gets them as they were. A second call before RestoreInterrupts does nothing.

#### RestoreInterrupts

```oberon
PROCEDURE RestoreInterrupts*;
```

Gives SIGINT and SIGQUIT back what they did before IgnoreInterrupts; nothing if they aren't being ignored by it.

#### CloseInput

```oberon
PROCEDURE CloseInput*(p: Process);
```

Closes p's in, if open, so the child reads the end of its input.

#### Close

```oberon
PROCEDURE Close*(p: Process);
```

Closes whichever of p's pipes are still open. It neither waits for p nor ends it.
