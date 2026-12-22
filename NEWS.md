# pounix's news

What changed in each release, newest first.

## 0.1.0 (unreleased)

The first release. It is tested with poc 0.21.0, and a library works
only with the poc that built it. An interface may still change before
1.0.0, and this file will say when one does.

Unix services that poc's runtime doesn't give, under `-OC`:

- `UnixUsers`: a server started as root becomes a user of its own.
- `UnixFiles`: paths resolved, files opened as descriptors, written,
  synced, renamed and removed with every failure reported, directories
  read and made, a path's or a descriptor's status, and waits with a
  time limit.
- `UnixProcesses`: programs run as child processes with no shell, their
  standard streams inherited, `/dev/null`, pipes, an open file or an
  earlier child's output, and their processor time.
- `UnixTerminals`: echo turned off and on, and pseudo-terminals for
  tests.
- `UnixErrors`: what went wrong, as the `errno` value and a text.
