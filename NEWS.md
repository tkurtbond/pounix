# pounix's news

What changed in each release, newest first.

## 0.1.0 (2026-12-22)

The first release. pounix gives Oberon-2 programs built with poc, the
Peaseblossom Oberon Compiler, the Unix services that poc's runtime
doesn't have. A call the system can fail returns `FALSE` and says why,
where poc's own `Files` halts.

- `UnixProcesses`: a program run as a child process, its arguments a
  list, with no shell and so no quoting. Its standard streams can be
  inherited, `/dev/null`, pipes, an open file, or an earlier child's
  output, for a pipeline. A program that can't be run is an error from
  `Start`, not an exit status of 127.
- `UnixFiles`: paths with their symbolic links resolved; the status of a
  path or a descriptor; files opened as descriptors, read, written,
  synced, renamed and removed; directories made, read and removed; and
  waiting for a descriptor, with a time limit.
- `UnixTerminals`: a terminal's echo turned off while a password is
  typed, and pseudo-terminals for tests.
- `UnixUsers`: a server started as root becoming another user for good.
- `UnixErrors`: what went wrong, as the `errno` value and a text.

It works under poc's `-OC` size model only, and needs nothing beyond the
C library. It is tested with poc 0.21.0 on Linux, FreeBSD, NetBSD and
OpenBSD. The reference is in `doc/`.
`make install` puts it in `~/.local/lib/poc`; a library works only
with the poc that built it, so install it again after upgrading poc.
Interfaces may still change.
