/* UnixFiles.c -- the C part of module UnixFiles (pounix): a path
   resolved, files by descriptor, and the names in a directory. POSIX
   only (realpath, open, fstat, stat, lstat, chmod, read, write, fsync,
   close, rename, unlink, mkdir, rmdir, getcwd, access, poll,
   clock_gettime, fdopendir, readdir, closedir; strlcpy, POSIX since
   2024, which OpenBSD's linker asks for over strcpy; st_mtim, POSIX
   since 2008), the same on Linux and the BSDs. From pogemini's GemFiles.c.

   Each function returns 0 or the errno value, never leaving it in
   errno for Oberon to fetch, and retries EINTR itself. Text crosses as
   an address and a length (UnixErrors.c). Labelled UnixFiles.-<name>. */

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define NAME(n) __asm__("UnixFiles.-" n)

typedef int64_t length;

/* UnixFiles.Mod's options, as bits, and kinds */
enum { OPT_NONBLOCKING = 1, OPT_NOFOLLOW = 2, OPT_CREATE = 4, OPT_TRUNCATE = 8,
	OPT_EXCLUSIVE = 16, OPT_APPEND = 32 };
enum { KIND_REGULAR = 1, KIND_DIRECTORY = 2, KIND_OTHER = 3, KIND_LINK = 4 };
/* the most descriptors wait_any takes: UnixFiles.Mod's MaxWait */
enum { MAX_WAIT = 64 };

int32_t unixfiles_resolve(const char *path, char *out, length max) NAME("resolve");
int32_t unixfiles_open_read(const char *path, int32_t options, int64_t *fd) NAME("open-read");
int32_t unixfiles_open_write(const char *path, int32_t options, int32_t mode, int64_t *fd) NAME("open-write");
int32_t unixfiles_kind(int64_t fd, int32_t *kind) NAME("kind");
int32_t unixfiles_mode(int64_t fd, int32_t *mode) NAME("mode");
int32_t unixfiles_change_mode(const char *path, int32_t mode) NAME("change-mode");
int32_t unixfiles_sync(int64_t fd) NAME("sync");
int32_t unixfiles_rename(const char *from, const char *to) NAME("rename");
int32_t unixfiles_remove(const char *path) NAME("remove");
int32_t unixfiles_read(int64_t fd, char *buf, length pos, length len, int64_t *n) NAME("read");
int32_t unixfiles_write(int64_t fd, const char *buf, length pos, length len, int64_t *n) NAME("write");
int32_t unixfiles_wait_readable(int64_t fd, int32_t ms, int32_t *ready) NAME("wait-readable");
void unixfiles_close(int64_t fd) NAME("close");
int32_t unixfiles_open_directory(const char *path, int32_t options, intptr_t *dir) NAME("open-directory");
int32_t unixfiles_next_name(intptr_t dir, char *name, length max) NAME("next-name");
void unixfiles_close_directory(intptr_t dir) NAME("close-directory");
int32_t unixfiles_status(const char *path, int32_t link, int64_t *info) NAME("status");
int32_t unixfiles_file_status(int64_t fd, int64_t *info) NAME("file-status");
int32_t unixfiles_make_directory(const char *path, int32_t mode) NAME("make-directory");
int32_t unixfiles_remove_directory(const char *path) NAME("remove-directory");
int32_t unixfiles_current_directory(char *out, length max) NAME("current-directory");
int32_t unixfiles_executable(const char *path) NAME("executable");
int32_t unixfiles_wait_any(const int64_t *fds, int32_t n, int32_t ms, int32_t *ready, int32_t *count) NAME("wait-any");

/* path with every symbolic link, "." and ".." resolved, into out, of
   max bytes: 0, or the errno value, ENAMETOOLONG if out is too short. */
int32_t unixfiles_resolve(const char *path, char *out, length max)
{
	char real[PATH_MAX];

	if (realpath(path, real) == NULL)
		return errno;
	if (strlcpy(out, real, (size_t)max) >= (size_t)max) {
		out[0] = '\0';
		return ENAMETOOLONG;
	}
	return 0;
}

/* Opens path for reading, close-on-exec, its descriptor in *fd. */
int32_t unixfiles_open_read(const char *path, int32_t options, int64_t *fd)
{
	int flags = O_RDONLY | O_CLOEXEC, d;

	if (options & OPT_NONBLOCKING)
		flags |= O_NONBLOCK;
	if (options & OPT_NOFOLLOW)
		flags |= O_NOFOLLOW;
	do
		d = open(path, flags);
	while (d < 0 && errno == EINTR);
	if (d < 0)
		return errno;
	*fd = d;
	return 0;
}

/* Opens path for writing, close-on-exec, its descriptor in *fd; a file
   created has mode, less the umask. */
int32_t unixfiles_open_write(const char *path, int32_t options, int32_t mode, int64_t *fd)
{
	int flags = O_WRONLY | O_CLOEXEC, d;

	if (options & OPT_NONBLOCKING)
		flags |= O_NONBLOCK;
	if (options & OPT_NOFOLLOW)
		flags |= O_NOFOLLOW;
	if (options & OPT_CREATE)
		flags |= O_CREAT;
	if (options & OPT_TRUNCATE)
		flags |= O_TRUNC;
	if (options & OPT_EXCLUSIVE)
		flags |= O_EXCL;
	if (options & OPT_APPEND)
		flags |= O_APPEND;
	do
		d = open(path, flags, (mode_t)mode);
	while (d < 0 && errno == EINTR);
	if (d < 0)
		return errno;
	*fd = d;
	return 0;
}

/* The permission bits of the file open on fd (and set-user-ID,
   set-group-ID and sticky), by fstat. */
int32_t unixfiles_mode(int64_t fd, int32_t *mode)
{
	struct stat st;

	if (fstat((int)fd, &st) != 0)
		return errno;
	*mode = (int32_t)(st.st_mode & 07777);
	return 0;
}

/* Sets the permission bits of the file path names, following a
   symbolic link, by chmod. */
int32_t unixfiles_change_mode(const char *path, int32_t mode)
{
	int r;

	do
		r = chmod(path, (mode_t)mode);
	while (r != 0 && errno == EINTR);
	return r != 0 ? errno : 0;
}

/* Writes what the system holds of fd's file out to the disk. */
int32_t unixfiles_sync(int64_t fd)
{
	int r;

	do
		r = fsync((int)fd);
	while (r != 0 && errno == EINTR);
	return r != 0 ? errno : 0;
}

/* Renames from as to, replacing what to names, in one step. */
int32_t unixfiles_rename(const char *from, const char *to)
{
	return rename(from, to) != 0 ? errno : 0;
}

/* Removes the name path (not a directory). */
int32_t unixfiles_remove(const char *path)
{
	return unlink(path) != 0 ? errno : 0;
}

/* The kind of file open on fd, by fstat. */
int32_t unixfiles_kind(int64_t fd, int32_t *kind)
{
	struct stat st;

	if (fstat((int)fd, &st) != 0)
		return errno;
	*kind = S_ISREG(st.st_mode) ? KIND_REGULAR
	    : S_ISDIR(st.st_mode) ? KIND_DIRECTORY : KIND_OTHER;
	return 0;
}

/* Reads up to len bytes into buf[pos..]: how many in *n, 0 at the
   end. */
int32_t unixfiles_read(int64_t fd, char *buf, length pos, length len, int64_t *n)
{
	ssize_t r;

	do
		r = read((int)fd, buf + pos, (size_t)len);
	while (r < 0 && errno == EINTR);
	if (r < 0)
		return errno;
	*n = r;
	return 0;
}

/* Writes up to len bytes from buf[pos..]: how many in *n. */
int32_t unixfiles_write(int64_t fd, const char *buf, length pos, length len, int64_t *n)
{
	ssize_t r;

	do
		r = write((int)fd, buf + pos, (size_t)len);
	while (r < 0 && errno == EINTR);
	if (r < 0)
		return errno;
	*n = r;
	return 0;
}

/* The milliseconds of the monotonic clock, for wait_readable's time
   left after EINTR. */
static int64_t now_ms(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

/* Waits up to ms milliseconds for fd to have something to read: *ready
   1 if it has, or is at its end (POLLHUP: some systems give it, not
   POLLIN, for a pipe whose writer has gone), or has an error that a
   read will report; 0 if ms passed first. A signal doesn't cut the
   wait short: poll is called again with the time left. EBADF if fd
   isn't open (POLLNVAL). */
int32_t unixfiles_wait_readable(int64_t fd, int32_t ms, int32_t *ready)
{
	struct pollfd p;
	int64_t end = now_ms() + ms, left = ms;
	int r;

	for (;;) {
		p.fd = (int)fd; p.events = POLLIN; p.revents = 0;
		r = poll(&p, 1, (int)left);
		if (r >= 0 || errno != EINTR)
			break;
		left = end - now_ms();
		if (left < 0)
			left = 0;
	}
	if (r < 0)
		return errno;
	if (r > 0 && (p.revents & POLLNVAL))
		return EBADF;
	*ready = r > 0 && (p.revents & (POLLIN | POLLHUP | POLLERR)) != 0;
	return 0;
}

/* Closes fd. EINTR isn't retried: on Linux and the BSDs the descriptor
   is gone either way, and another thread may have reused its number. */
void unixfiles_close(int64_t fd)
{
	close((int)fd);
}

/* Opens the directory path for reading its names, close-on-exec, as
   *dir. O_DIRECTORY makes anything else ENOTDIR before fdopendir, so a
   FIFO is never opened for reading; fdopendir then owns the descriptor,
   and closedir closes it. */
int32_t unixfiles_open_directory(const char *path, int32_t options, intptr_t *dir)
{
	int flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC, d, e;
	DIR *p;

	if (options & OPT_NOFOLLOW)
		flags |= O_NOFOLLOW;
	do
		d = open(path, flags);
	while (d < 0 && errno == EINTR);
	if (d < 0)
		return errno;
	p = fdopendir(d);
	if (p == NULL) {
		e = errno;
		close(d);
		return e;
	}
	*dir = (intptr_t)p;
	return 0;
}

/* The directory's next name, but "." and "..", into name, of max
   bytes: "" at the end. ENAMETOOLONG if it doesn't fit, and that name
   is passed over. readdir gives NULL both at the end and on an error,
   which only errno tells apart. */
int32_t unixfiles_next_name(intptr_t dir, char *name, length max)
{
	struct dirent *e;

	name[0] = '\0';
	for (;;) {
		errno = 0;
		e = readdir((DIR *)dir);
		if (e == NULL)
			return errno;
		if (strcmp(e->d_name, ".") != 0 && strcmp(e->d_name, "..") != 0)
			break;
	}
	if (strlcpy(name, e->d_name, (size_t)max) >= (size_t)max) {
		name[0] = '\0';
		return ENAMETOOLONG;
	}
	return 0;
}

/* Closes the directory and its descriptor. */
void unixfiles_close_directory(intptr_t dir)
{
	closedir((DIR *)dir);
}

/* Puts what st says into info, as unixfiles_status gives it: kind,
   size, inode, device, permission bits, and the time modified in
   seconds and nanoseconds. */
static void fill_info(const struct stat *st, int64_t *info)
{
	info[0] = S_ISREG(st->st_mode) ? KIND_REGULAR
	    : S_ISDIR(st->st_mode) ? KIND_DIRECTORY
	    : S_ISLNK(st->st_mode) ? KIND_LINK : KIND_OTHER;
	info[1] = (int64_t)st->st_size;
	info[2] = (int64_t)st->st_ino;
	info[3] = (int64_t)st->st_dev;
	info[4] = (int64_t)(st->st_mode & 07777);
	info[5] = (int64_t)st->st_mtim.tv_sec;
	info[6] = (int64_t)st->st_mtim.tv_nsec;
}

/* What stat (or lstat, if link) says of path, into info: [0] its kind,
   [1] size, [2] inode, [3] device, [4] permission bits, [5] and [6] the
   time it was last modified, seconds and nanoseconds. Each as 64 bits,
   whatever the system's own types (st_ino and st_dev may be unsigned
   64). */
int32_t unixfiles_status(const char *path, int32_t link, int64_t *info)
{
	struct stat st;
	int r;

	do
		r = link ? lstat(path, &st) : stat(path, &st);
	while (r != 0 && errno == EINTR);
	if (r != 0)
		return errno;
	fill_info(&st, info);
	return 0;
}

/* As unixfiles_status, of the file open as fd (fstat): what a program
   reading its standard input learns of it, such as whether it is the
   same file as one named (inode and device). */
int32_t unixfiles_file_status(int64_t fd, int64_t *info)
{
	struct stat st;
	int r;

	do
		r = fstat((int)fd, &st);
	while (r != 0 && errno == EINTR);
	if (r != 0)
		return errno;
	fill_info(&st, info);
	return 0;
}

/* Makes the directory path with mode, less the umask. */
int32_t unixfiles_make_directory(const char *path, int32_t mode)
{
	int r;

	do
		r = mkdir(path, (mode_t)mode);
	while (r != 0 && errno == EINTR);
	return r != 0 ? errno : 0;
}

/* Removes the empty directory path. */
int32_t unixfiles_remove_directory(const char *path)
{
	int r;

	do
		r = rmdir(path);
	while (r != 0 && errno == EINTR);
	return r != 0 ? errno : 0;
}

/* The current directory into out, of max bytes: ERANGE if it doesn't
   fit, and out empty. */
int32_t unixfiles_current_directory(char *out, length max)
{
	if (max <= 0)
		return ERANGE;
	if (getcwd(out, (size_t)max) == NULL) {
		out[0] = '\0';
		return errno;
	}
	return 0;
}

/* 1 if path names something not a directory that this process may run
   (access X_OK, which counts the real user), as a search of PATH asks;
   else 0. */
int32_t unixfiles_executable(const char *path)
{
	struct stat st;

	if (stat(path, &st) != 0 || S_ISDIR(st.st_mode))
		return 0;
	return access(path, X_OK) == 0;
}

/* Waits up to ms milliseconds, or without end if ms is negative, for
   any of fds[0..n-1] to have something to read, as wait_readable does
   for one: ready[i] 1 for each that has, *count how many. A negative
   descriptor is passed over (poll ignores it) and is never ready. EBADF
   if one isn't open. */
int32_t unixfiles_wait_any(const int64_t *fds, int32_t n, int32_t ms, int32_t *ready, int32_t *count)
{
	struct pollfd p[MAX_WAIT];
	int64_t end = now_ms() + ms, left = ms;
	int32_t i;
	int r;

	if (n < 0 || n > MAX_WAIT)
		return EINVAL;
	for (;;) {
		for (i = 0; i < n; i++) {
			p[i].fd = (int)fds[i]; p[i].events = POLLIN; p[i].revents = 0;
		}
		r = poll(p, (nfds_t)n, ms < 0 ? -1 : (int)left);
		if (r >= 0 || errno != EINTR)
			break;
		if (ms >= 0) {
			left = end - now_ms();
			if (left < 0)
				left = 0;
		}
	}
	if (r < 0)
		return errno;
	*count = 0;
	for (i = 0; i < n; i++) {
		if (p[i].fd >= 0 && (p[i].revents & POLLNVAL))
			return EBADF;
		ready[i] = p[i].fd >= 0 && (p[i].revents & (POLLIN | POLLHUP | POLLERR)) != 0;
		*count += ready[i];
	}
	return 0;
}
