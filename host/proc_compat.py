"""Cross-platform process inspection helpers for Agent Lights.

Linux uses the native /proc fast path. macOS falls back to ps/lsof.
Windows uses tasklist/ctypes/os.kill with best-effort semantics.

Every function is defensive: a process that exits mid-inspection must
never raise an unhandled error.
"""

from __future__ import annotations

import os
import shlex
import subprocess
import sys
import time

IS_LINUX = sys.platform.startswith('linux')
IS_MACOS = sys.platform == 'darwin'
IS_WINDOWS = os.name == 'nt'

_CLK_TCK_CACHE = None
_BOOT_TIME_CACHE = None


def _run(cmd, timeout=1.5):
    """Run a subprocess with LC_ALL=C (for stable ps/lstart parsing) and return stdout, or None on failure."""
    try:
        env = None
        if not IS_WINDOWS:
            env = dict(os.environ, LC_ALL='C', LANG='C')
        out = subprocess.run(
            cmd, capture_output=True, text=True, timeout=timeout, env=env
        )
        if out.returncode != 0:
            return None
        return out.stdout
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


def clk_tck() -> int:
    """Clock ticks per second on POSIX, else a sane default."""
    global _CLK_TCK_CACHE
    if _CLK_TCK_CACHE is None:
        val = 100
        if hasattr(os, 'sysconf'):
            try:
                val = int(os.sysconf('SC_CLK_TCK'))
            except (ValueError, OSError):
                val = 100
        _CLK_TCK_CACHE = max(1, val)
    return _CLK_TCK_CACHE


def my_uid() -> int:
    """Current real uid, or 0 where uid is meaningless."""
    if hasattr(os, 'getuid'):
        try:
            return os.getuid()
        except OSError:
            return 0
    return 0


def boot_time() -> float:
    """System boot time as a unix epoch float (cached). 0.0 if unknown."""
    global _BOOT_TIME_CACHE
    if _BOOT_TIME_CACHE is not None:
        return _BOOT_TIME_CACHE
    bt = 0.0
    if IS_LINUX:
        try:
            with open('/proc/stat', 'r') as f:
                for line in f:
                    if line.startswith('btime '):
                        bt = float(line.split()[1])
                        break
        except (OSError, ValueError, IndexError):
            bt = 0.0
    elif IS_MACOS:
        out = _run(['sysctl', '-n', 'kern.boottime'])
        if out:
            for part in out.replace(',', ' ').split():
                if part.startswith('sec='):
                    try:
                        bt = float(part.split('=', 1)[1])
                    except ValueError:
                        bt = 0.0
                    break
    _BOOT_TIME_CACHE = bt
    return bt


def stat_proc(pid: int) -> tuple:
    """Return (comm, ppid, tty_nr, starttime_str) for pid.

    Raises OSError/FileNotFoundError if the process does not exist.
    """
    if IS_LINUX:
        try:
            with open('/proc/%d/stat' % pid, 'r') as f:
                data = f.read()
        except (OSError, ValueError):
            raise OSError('no such process: %d' % pid)
        try:
            lpar = data.find('(')
            rpar = data.rfind(')')
            comm = data[lpar + 1:rpar]
            rest = data[rpar + 2:].split()
            return (comm, int(rest[1]), int(rest[4]), rest[19])
        except (IndexError, ValueError):
            raise OSError('malformed stat for pid %d' % pid)
    if IS_MACOS:
        out = _run(['ps', '-o', 'ppid=,tty=,lstart=,comm=', '-p', str(pid)])
        if out is None or not out.strip():
            raise OSError('no such process: %d' % pid)
        lines = [ln for ln in out.splitlines() if ln.strip()]
        if not lines:
            raise OSError('no such process: %d' % pid)
        line = lines[0].rstrip()
        # lstart is a fixed-width 5-field timestamp; parse from the right:
        # comm may contain spaces, so split off ppid, tty, then 5 lstart fields.
        try:
            parts = line.split(None, 2)
            ppid = int(parts[0])
            tty = parts[1]
            remainder = parts[2]
            lstart_fields = remainder.split(None, 5)
            lstart = ' '.join(lstart_fields[:5])
            comm = lstart_fields[5] if len(lstart_fields) > 5 else ''
            tty_nr = 1 if tty not in ('', '??', '?') else 0
            start = _normalize_lstart(lstart)
            return (os.path.basename(comm), ppid, tty_nr, start)
        except (IndexError, ValueError):
            raise OSError('malformed ps output for pid %d' % pid)
    if IS_WINDOWS:
        if not _windows_exists(pid):
            raise OSError('no such process: %d' % pid)
        return ('', 0, 1, str(pid))
    raise OSError('unsupported platform')


def _normalize_lstart(lstart: str) -> str:
    """Normalize a ps lstart string into a stable sortable token."""
    try:
        st = time.strptime(lstart, '%a %b %d %H:%M:%S %Y')
        return str(int(time.mktime(st)))
    except (ValueError, OverflowError):
        return lstart


def _windows_exists(pid: int) -> bool:
    """Best-effort existence check on Windows."""
    try:
        import ctypes
        PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
        k32 = ctypes.windll.kernel32  # type: ignore[attr-defined]
        h = k32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid)
        if h:
            k32.CloseHandle(h)
            return True
    except Exception:
        pass
    out = _run(['tasklist', '/FI', 'PID eq %d' % pid, '/FO', 'CSV', '/NH'],
               timeout=1.5)
    if out and str(pid) in out:
        return True
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False
    except Exception:
        return False


def is_zombie(pid: int) -> bool:
    """True if the process is a zombie (or otherwise dead-but-listed)."""
    if IS_LINUX:
        try:
            with open('/proc/%d/stat' % pid, 'r') as f:
                data = f.read()
            rpar = data.rfind(')')
            return data[rpar + 2:].split()[0] in ('Z', 'X')
        except (OSError, ValueError, IndexError):
            return False
    if IS_MACOS:
        out = _run(['ps', '-o', 'stat=', '-p', str(pid)])
        if out is None:
            return False
        return out.strip().startswith('Z')
    return False


def is_alive(pid: int, start: str = '') -> bool:
    """True if pid exists, is not a zombie, and start token matches."""
    if IS_LINUX:
        try:
            with open('/proc/%d/stat' % pid, 'r') as f:
                data = f.read()
        except (OSError, ValueError):
            return False
        try:
            rpar = data.rfind(')')
            rest = data[rpar + 2:].split()
            if rest[0] in ('Z', 'X'):
                return False
            if start and rest[19] != start:
                return False
            return True
        except (IndexError, ValueError):
            return False
    if IS_MACOS:
        try:
            comm, _ppid, _tty, got_start = stat_proc(pid)
        except OSError:
            return False
        if is_zombie(pid):
            return False
        if start and got_start != start:
            return False
        return bool(comm) or True
    if IS_WINDOWS:
        return _windows_exists(pid)
    return False


def argv(pid: int) -> list:
    """Command line of the process as a list of strings."""
    if IS_LINUX:
        try:
            with open('/proc/%d/cmdline' % pid, 'rb') as f:
                raw = f.read()
        except (OSError, ValueError):
            return []
        parts = [p.decode('utf-8', 'replace') for p in raw.split(b'\0') if p]
        return parts
    if IS_MACOS:
        out = _run(['ps', '-o', 'args=', '-p', str(pid)])
        if not out:
            return []
        line = out.strip()
        try:
            return shlex.split(line)
        except ValueError:
            return line.split()
    return []


def proc_cwd(pid: int) -> str:
    """Current working directory of the process, or ''."""
    if IS_LINUX:
        try:
            return os.readlink('/proc/%d/cwd' % pid)
        except (OSError, ValueError):
            return ''
        return ''
    if IS_MACOS:
        out = _run(['lsof', '-a', '-p', str(pid), '-d', 'cwd', '-Fn'],
                   timeout=1.0)
        if not out:
            return ''
        for line in out.splitlines():
            if line.startswith('n'):
                return line[1:]
    return ''


def exe_names(pid: int, comm: str = '') -> set:
    """Lowercase set of plausible executable names for the process."""
    names = set()
    if comm:
        names.add(comm.lower())
    for arg in argv(pid)[:2]:
        base = os.path.basename(arg)
        if base:
            names.add(base.lower())
    if IS_LINUX:
        try:
            exe = os.readlink('/proc/%d/exe' % pid)
            for part in exe.split('/'):
                if part:
                    names.add(part.lower())
        except (OSError, ValueError):
            pass
    names.discard('')
    return names


def proc_environ(pid: int) -> dict:
    """Environment variables of the process (Linux only)."""
    env = {}
    if not IS_LINUX:
        return env
    try:
        with open('/proc/%d/environ' % pid, 'rb') as f:
            raw = f.read()
    except (OSError, ValueError):
        return env
    for chunk in raw.split(b'\0'):
        if not chunk:
            continue
        try:
            key, _, val = chunk.decode('utf-8', 'replace').partition('=')
        except ValueError:
            continue
        if key:
            env[key] = val
    return env


def proc_fd_targets(pid: int) -> list:
    """List of fd target strings (Linux only)."""
    targets = []
    if not IS_LINUX:
        return targets
    try:
        fd_dir = '/proc/%d/fd' % pid
        for name in os.listdir(fd_dir):
            try:
                targets.append(os.readlink(os.path.join(fd_dir, name)))
            except (OSError, ValueError):
                continue
    except (OSError, ValueError):
        pass
    return targets


def list_pids() -> list:
    """All visible pids on the system."""
    if IS_LINUX:
        pids = []
        try:
            for name in os.listdir('/proc'):
                if name.isdigit():
                    pids.append(int(name))
        except OSError:
            pass
        return pids
    if IS_MACOS:
        out = _run(['ps', '-axo', 'pid='])
        if not out:
            return []
        pids = []
        for line in out.splitlines():
            tok = line.strip().split()
            if tok and tok[0].isdigit():
                pids.append(int(tok[0]))
        return pids
    return []


def proc_uid(pid: int) -> 'int | None':
    """Owner uid of the process, or None if unknown."""
    if IS_LINUX:
        try:
            return os.stat('/proc/%d' % pid).st_uid
        except (OSError, ValueError):
            return None
    if IS_MACOS:
        out = _run(['ps', '-o', 'uid=', '-p', str(pid)])
        if out:
            tok = out.strip().split()
            if tok and tok[0].isdigit():
                return int(tok[0])
        return None
    if IS_WINDOWS:
        return 0
    return None


def proc_start_epoch(pid: int, start_token: str) -> 'float | None':
    """Approximate process start time as a unix epoch float."""
    if not start_token:
        return None
    if IS_LINUX:
        try:
            return boot_time() + int(start_token) / clk_tck()
        except (ValueError, ZeroDivisionError, OSError):
            return None
    if IS_MACOS:
        try:
            st = time.strptime(start_token, '%a %b %d %H:%M:%S %Y')
            return float(time.mktime(st))
        except (ValueError, OverflowError):
            pass
        try:
            return float(start_token)
        except ValueError:
            return None
    return None


def list_procs_snapshot(comm_filter: str | None = None, uid_filter: int | None = None) -> list:
    """Return list of dicts {pid, ppid, uid, tty, zombie, start, comm} in a single fast pass.

    On macOS this runs ONE `ps` subprocess instead of O(N) per-PID calls.
    """
    out = []
    if IS_LINUX:
        try:
            names = os.listdir('/proc')
        except OSError:
            return out
        for name in names:
            if not name.isdigit():
                continue
            pid = int(name)
            try:
                if uid_filter is not None and os.stat('/proc/%d' % pid).st_uid != uid_filter:
                    continue
                with open('/proc/%d/stat' % pid) as f:
                    s = f.read()
                comm = s[s.index('(') + 1:s.rindex(')')]
                if comm_filter and comm != comm_filter:
                    continue
                rest = s[s.rindex(')') + 2:].split()
                state_ch = rest[0]
                ppid = int(rest[1])
                tty = int(rest[4])
                start = rest[19]
                uid = uid_filter if uid_filter is not None else os.stat('/proc/%d' % pid).st_uid
                out.append({
                    'pid': pid, 'ppid': ppid, 'uid': uid, 'tty': tty,
                    'zombie': state_ch in ('Z', 'X'), 'start': start, 'comm': comm,
                })
            except Exception:
                continue
        return out
    if IS_MACOS:
        raw = _run(['ps', '-axo', 'pid=,ppid=,uid=,tty=,stat=,lstart=,comm='], timeout=1.5)
        if not raw:
            return out
        for line in raw.splitlines():
            parts = line.strip().split()
            # pid ppid uid tty stat Dow Mon DD HH:MM:SS YYYY comm...
            if len(parts) < 11:
                continue
            try:
                pid = int(parts[0])
                ppid = int(parts[1])
                uid = int(parts[2])
            except ValueError:
                continue
            if uid_filter is not None and uid != uid_filter:
                continue
            tty_s = parts[3]
            stat_s = parts[4]
            start = _normalize_lstart(' '.join(parts[5:10]))
            comm = os.path.basename(' '.join(parts[10:]))
            if comm_filter and comm != comm_filter:
                continue
            out.append({
                'pid': pid, 'ppid': ppid, 'uid': uid,
                'tty': 0 if tty_s in ('', '?', '??', '-') else 1,
                'zombie': stat_s.startswith(('Z', 'X')), 'start': start, 'comm': comm,
            })
        return out
    return out