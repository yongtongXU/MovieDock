"""Python 3 receiver sent over one SSH connection. Never installed on the NAS."""

import time, os, sys, hashlib, json, shutil, fcntl, ctypes, unicodedata, re, stat
from pathlib import Path

CHUNK = 1024 * 1024
VIDEO = set(
    ".mp4 .m4v .avi .mkv .wmv .webm .mov .ts .mpg .mpeg .flv .vob .iso .3gp .rmvb .m2ts .asf .m2t .mts .rm .f4v".split()
)


def require(test, msg):
    if not test:
        raise ValueError(msg)


def norm(s):
    return unicodedata.normalize("NFC", s).casefold()


def line():
    b = sys.stdin.buffer.readline(1024 * 1024)
    if not b:
        raise EOFError()
    return json.loads(b)


def send(**kw):
    print(json.dumps(kw), flush=True)


BLOCK = 4 * 1024**2


def stamp(p):
    st = p.lstat()
    require(stat.S_ISREG(st.st_mode), "视频不是普通文件，请重新扫描")
    return [st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns]


def read_digest(p, expected, n, kind, notify):
    """Hash a common logical length. Read the optional trailing byte separately."""
    require(kind in ("sample", "full") and 0 < n <= expected[2] <= n + 1, "无效的校验范围")
    require(stamp(p) == expected, "视频有变化，请重新扫描")
    ranges = (
        [(0, n)]
        if kind == "full" or n <= 3 * BLOCK
        else [(0, BLOCK), ((n - BLOCK) // 2, BLOCK), (n - BLOCK, BLOCK)]
    )
    total = sum(length for _, length in ranges)
    done = 0
    h = hashlib.sha256()
    notify(0, total)
    with p.open("rb", buffering=0) as f:
        for offset, length in ranges:
            f.seek(offset)
            while length:
                b = f.read(min(CHUNK, length))
                require(b, "视频读取不完整")
                h.update(b)
                length -= len(b)
                done += len(b)
                notify(done, total)
        tail = f.read(2)
    require(len(tail) == expected[2] - n and stamp(p) == expected, "校验时文件发生变化")
    return dict(sha=h.hexdigest(), zero=(tail == bytes(1)))


def reporter(phase):
    last = 0

    def update(n, total):
        nonlocal last
        now = time.monotonic()
        if n == 0 or n == total or now - last >= 0.22:
            send(progress=phase, done=n, total=total)
            last = now

    return update


def rel(d):
    require(
        d
        and not d.startswith("/")
        and all(a not in ("", ".", "..") and not a.startswith(".") for a in d.split("/")),
        "目标路径无效",
    )
    p = root / d
    require(p.resolve() == p, "目标含有符号链接")
    return p


def guard():
    require(
        root.resolve() == root
        and root.is_dir()
        and root.samefile(cfg["fnos_alias"])
        and os.path.ismount(cfg["mount"])
        and root.stat().st_dev == os.fstat(lock).st_dev
        and os.path.samestat(root.stat(), os.fstat(lock)),
        "HGST 挂载或映射异常",
    )


def syncdir(p):
    fd = os.open(p, os.O_DIRECTORY | os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def inventory():
    out = []

    def fail(e):
        raise e

    for d, dirs, files in os.walk(root, onerror=fail):
        dirs[:] = [n for n in dirs if not n.startswith(".") and not (Path(d) / n).is_symlink()]
        for name in files:
            if name.startswith(".") or Path(name).suffix.lower() not in VIDEO:
                continue
            p = Path(d) / name
            if not p.is_symlink() and p.is_file():
                out.append((p, p.stat().st_size))
                if len(out) % 500 == 0:
                    send(progress="索引 HGST", done=len(out), total=0)
    return out


class Catalog:
    """Index once per SSH session. The original regex remains the final code check."""
    def __init__(self, entries):
        self.entries = []
        self.by_size = {}
        self.by_number = {}
        for entry in entries:
            self.append(entry)

    def append(self, entry):
        p, size = entry
        path = str(p.relative_to(root))
        idx = len(self.entries)
        self.entries.append((p, size, path))
        self.by_size.setdefault(size, []).append(idx)
        for num in {x.lstrip("0") for x in re.findall(r"\d+", path)}:
            self.by_number.setdefault(num, []).append(idx)

    def candidates(self, parts, size):
        # The final numeric token is bounded on the right by the match expression.
        # Adjacent digits before it are possible if the code separator is omitted.
        num = parts[-1]
        if not num.isdecimal() or (parts[0] != "FC2" and len(parts)>1 and parts[-2][-1:].isdigit()):
            return iter(self.entries)
        indices = set(self.by_number.get(num.lstrip("0"), ()))
        if parts[0] == "FC2":
            # In compact FC212345, the numeric index includes the 2 from the prefix.
            indices.update(self.by_number.get("2" + num, ()))
        for n in range(size-1, size+2):
            indices.update(self.by_size.get(n, ()))
        return (self.entries[i] for i in sorted(indices))


def compare(job):
    dst = rel(job["target"])
    n = job["size"]
    code = job["code"]
    parts = re.split("[-_]", code)
    pat = r"(?<![a-z0-9])" + r"[ _.-]*".join(map(re.escape, parts)) + r"(?![0-9])"
    fc2 = re.fullmatch(r"FC2[ _.-]*(?:PPV[ _.-]*)?([0-9]{2,9})", code, re.I)
    if fc2:
        parts = ["FC2", fc2[1]]
        pat = r"(?<![a-z0-9])fc2[ _./-]*(?:ppv[ _./-]*)?" + fc2[1] + r"(?!\d)"
    if parts[0] == "HEYZO":
        pat = r"heyzo[_. -]*0*" + str(int(parts[-1])) + r"(?!\d)"
    pattern = re.compile(pat, re.I)
    matches = []
    possible = []
    probable = None
    for p, m, path in videos.candidates(parts, n):
        # A HEYZO bucket such as HEYZO-1001- is not film 1001.
        search_path = path
        if parts[0] == "HEYZO":
            search_path = "/".join(
                x for x in path.split("/") if not re.fullmatch(r"HEYZO-\d{4}-(?:\d{4})?", x, re.I)
            )
        same = bool(pattern.search(search_path))
        if m > 0 and abs(m - n) <= 1:
            possible.append((not same, p, m, path))
        if same:
            matches.append(path)
    for _, p, m, path in sorted(possible):
        require(p.resolve() == p, "候选文件路径已变化")
        identity = stamp(p)
        require(identity[2] == m, "存档大小发生变化，请重新扫描")
        send(candidate=path, stamp=identity)
        while True:
            req = line()
            kind = req.get("digest")
            if not kind:
                break
            progress = reporter("HGST 抽样" if kind == "sample" else "HGST 全量校验")
            send(value=read_digest(p, identity, min(n, m), kind, progress))
        require(stamp(p) == identity, "存档在比对时发生变化，请重试")
        verdict = req.get("match")
        require(verdict in ("different", "probable", "confirmed"), "比对结果无效")
        if verdict == "confirmed":
            reason = "SHA-256 一致" if n == m else ("本机" if n > m else "存档") + "仅在末尾多一个 00"
            return dict(status="duplicate", reason=reason, existing=path)
        if verdict == "probable":
            require(not cfg["write"], "归档前必须完成完整校验")
            if not probable:
                probable = path
    if probable:
        return dict(status="probable", reason="三段抽样相符，尚未完整校验", existing=probable)
    if os.path.lexists(dst) or matches:
        return dict(
            status="conflict",
            reason="同番号内容不同或目录已存在",
            existing=" ｜ ".join(matches[:4]) or job["target"],
        )
    return dict(status="new", reason="未发现重复", existing="")


def receive(job, final):
    guard()
    names = job["files"]
    require(len(names) == 5 and len(set(x[0] for x in names)) == 5, "文件数不匹配")
    for name, n, digest in names:
        require(
            Path(name).name == name
            and not name.startswith(".")
            and 0 < n
            and re.fullmatch("[0-9a-f]{64}", digest),
            "无效的文件清单",
        )
    require(names[0][2] == job["sha"] and names[0][1] == job["size"], "视频校验值不一致")
    require(not os.path.lexists(final), "目的目录已经存在")
    require(shutil.disk_usage(root).free > sum(x[1] for x in names) + 128 * CHUNK, "HGST 剩余空间不足")
    final.parent.mkdir(parents=True, exist_ok=True)
    require(
        final.parent.resolve() == final.parent and final.parent.stat().st_dev == root.stat().st_dev,
        "目标不在 HGST",
    )
    key = hashlib.sha256(json.dumps([str(final), names]).encode()).hexdigest()[:24]
    stage = final.parent / (".moviedock-" + key)
    stage.mkdir(exist_ok=True)
    require(
        stage.resolve() == stage and stage.is_dir() and set(os.listdir(stage)) <= {x[0] for x in names},
        "临时目录含未知文件",
    )
    for name, n, digest in names:
        f = stage / name
        require(not f.is_symlink(), "临时文件链接异常")
        h = hashlib.sha256()
        if f.exists():
            st = f.lstat()
            require(stat.S_ISREG(st.st_mode) and st.st_nlink == 1 and st.st_size <= n, "临时文件异常")
            progress = reporter("HGST 断点校验")
            progress(0, st.st_size)
            with f.open("rb") as prev:
                for b in iter(lambda: prev.read(CHUNK), b""):
                    h.update(b)
                    progress(prev.tell(), st.st_size)
        offset = f.stat().st_size if f.exists() else 0
        send(offset=offset, prefix=h.hexdigest())
        require(line().get("resume") is True, "未确认续传")
        with f.open("ab" if f.exists() else "xb") as out:
            left = n - offset
            while left:
                data = sys.stdin.buffer.read(min(left, CHUNK))
                if not data:
                    raise EOFError()
                out.write(data)
                h.update(data)
                left -= len(data)
            out.flush()
            os.fsync(out.fileno())
        require(h.hexdigest() == digest and f.stat().st_size == n, "写入校验失败，已保留临时文件")
        send(received=n)
    if cfg["verify_disk"]:
        send(verifying=True)
        for name, n, digest in names:
            result = read_digest(
                stage / name,
                stamp(stage / name),
                n,
                "full",
                reporter("HGST 读回校验") if name == names[0][0] else lambda *_: None,
            )
            require(result["sha"] == digest, "读回校验未通过")
    guard()
    syncdir(stage)
    require(set(os.listdir(stage)) == {x[0] for x in names}, "文件清单不一致")
    libc = ctypes.CDLL(None, use_errno=True)
    old, new = os.fsencode(stage), os.fsencode(final)
    result = (
        libc.renamex_np(old, new, 4)
        if sys.platform == "darwin"
        else libc.renameat2(-100, old, -100, new, 1)
    )
    if result:
        e = ctypes.get_errno()
        raise OSError(e, os.strerror(e))
    syncdir(final.parent)
    require(all((final / name).stat().st_size == n for name, n, _ in names), "最终文件大小不符")
    videos.append((final / names[0][0], job["size"]))
    return stamp(final / names[0][0])


def run():
    global cfg, root, lock, videos
    cfg = line()
    root = Path(cfg["archive"])
    lock = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    guard()
    try:
        fcntl.flock(lock, (fcntl.LOCK_EX if cfg["write"] else fcntl.LOCK_SH) | fcntl.LOCK_NB)
    except BlockingIOError:
        raise ValueError("另一个归档任务正在使用 HGST")
    videos = Catalog(inventory())
    send(count=len(videos.entries))
    while True:
        job = line()
        if job.get("finish"):
            break
        guard()
        res = compare(job)
        send(**res)
        decision = line()
        if decision.get("skip"):
            continue
        require(cfg["write"] and res["status"] != "duplicate", "只读任务或重复影片")
        job.update(files=decision["files"], sha=decision["sha"])
        d = job["target"]
        if res["status"] == "conflict":
            require(decision.get("version"), "版本未经选择")
            d += "（版本-" + job["sha"][:10] + "）"
        identity = receive(job, rel(d))
        send(done=d, stamp=identity)
    send(finished=True)


if __name__ == "__main__":
    try:
        run()
    except EOFError:
        sys.exit(2)
    except Exception as e:
        send(error=str(e))
        sys.exit(1)
