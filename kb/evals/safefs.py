"""File access under a run dir that untrusted code has written: nothing leads out of it.

A check of a path followed by a use of it can be raced by a process that code left behind, so every
component is opened from the descriptor of its parent with O_NOFOLLOW.
"""

from __future__ import annotations

import contextlib
import errno
import os
import stat
from pathlib import Path


class UnsafePath(OSError):
    pass


def _refuse(rel: str, why: str) -> UnsafePath:
    return UnsafePath(f"refusing {rel} in the run dir: {why}")


@contextlib.contextmanager
def _directory(root: Path, parts: tuple[str, ...], create: bool = False):
    """A descriptor of root/parts, none of which is a link."""
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    current = os.open(root, flags)
    try:
        for index, part in enumerate(parts):
            if create:
                with contextlib.suppress(FileExistsError):
                    os.mkdir(part, dir_fd=current)
            try:
                below = os.open(part, flags, dir_fd=current)
            except OSError as error:
                if error.errno not in (errno.ELOOP, errno.ENOTDIR):
                    raise
                raise _refuse("/".join(parts[: index + 1]), "a link or not a directory") from error
            os.close(current)
            current = below
        yield current
    finally:
        os.close(current)


def _split(rel: str) -> tuple[tuple[str, ...], str]:
    *parents, name = rel.split("/")
    if any(part in ("", ".", "..") for part in (*parents, name)):
        raise _refuse(rel, "not a plain relative path")
    return tuple(parents), name


def _lstat(name: str, parent: int) -> os.stat_result | None:
    try:
        return os.stat(name, dir_fd=parent, follow_symlinks=False)
    except FileNotFoundError:
        return None


def _require_own_file(info: os.stat_result, rel: str) -> None:
    if stat.S_ISLNK(info.st_mode):
        raise _refuse(rel, "a link")
    if not stat.S_ISREG(info.st_mode):
        raise _refuse(rel, "not a regular file")
    # another name of the same file can be anywhere
    if info.st_nlink > 1:
        raise _refuse(rel, "a hard link")


def read_file(root: Path, rel: str, follow: bool = False) -> tuple[bytes, int]:
    """(content, permission bits). follow takes one link, if its target is in the run dir."""
    parents, name = _split(rel)
    with _directory(root, parents) as parent:
        info = _lstat(name, parent)
        if follow and info and stat.S_ISLNK(info.st_mode):
            link = os.readlink(name, dir_fd=parent)
            target = os.path.normpath(os.path.join(root, *parents, link))
            if not Path(target).is_relative_to(root):
                raise _refuse(rel, "a link that leaves the run dir")
            return read_file(root, str(Path(target).relative_to(root)))
        if info:
            # before the open too: some file types cannot be opened at all
            _require_own_file(info, rel)
        # nonblocking: a FIFO swapped in would otherwise wait for a writer
        descriptor = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
        with os.fdopen(descriptor, "rb") as source:
            opened = os.fstat(descriptor)
            _require_own_file(opened, rel)
            return source.read(), stat.S_IMODE(opened.st_mode)


def read_bytes(root: Path, rel: str, follow: bool = False) -> bytes:
    return read_file(root, rel, follow)[0]


def write_bytes(root: Path, rel: str, data: bytes, mode: int = 0o644, parents: bool = False) -> None:
    """Replaces the file with a new one, so that no write goes into an existing inode."""
    directories, name = _split(rel)
    with _directory(root, directories, create=parents) as parent:
        info = _lstat(name, parent)
        if info:
            _require_own_file(info, rel)
            os.unlink(name, dir_fd=parent)
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
        with os.fdopen(os.open(name, flags, mode, dir_fd=parent), "wb") as out:
            # the umask applies to the open
            os.fchmod(out.fileno(), mode)
            out.write(data)


def make_dirs(root: Path, rel: str) -> None:
    parents, name = _split(rel)
    with _directory(root, (*parents, name), create=True):
        pass


def make_new_dir(root: Path, rel: str) -> None:
    """Refuses whatever is there already."""
    parents, name = _split(rel)
    with _directory(root, parents) as parent:
        try:
            os.mkdir(name, dir_fd=parent)
        except FileExistsError as error:
            raise _refuse(rel, "it exists already") from error


def _remove_entry(name: str, parent: int) -> None:
    info = _lstat(name, parent)
    if not info:
        return
    if not stat.S_ISDIR(info.st_mode):
        os.unlink(name, dir_fd=parent)
        return
    directory = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
    try:
        with os.scandir(directory) as entries:
            children = [entry.name for entry in entries]
        for child in children:
            _remove_entry(child, directory)
    finally:
        os.close(directory)
    os.rmdir(name, dir_fd=parent)


def remove(root: Path, rel: str) -> None:
    """Removes a file, link or tree, if present. Links are removed, not followed."""
    parents, name = _split(rel)
    try:
        with _directory(root, parents) as parent:
            _remove_entry(name, parent)
    except FileNotFoundError:
        pass


def copy_tree(source: Path, root: Path, rel: str) -> None:
    """Copies a trusted directory to rel, which may hold files already."""
    make_dirs(root, rel)
    for path in sorted(source.rglob("*")):
        target = f"{rel}/{path.relative_to(source).as_posix()}"
        if path.is_dir():
            make_dirs(root, target)
        else:
            write_bytes(root, target, path.read_bytes(), stat.S_IMODE(path.stat().st_mode))
