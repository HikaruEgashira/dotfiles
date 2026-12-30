import json
import os
from pathlib import Path
import stat
import sys
import tempfile


def revision(info):
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def apply_limits(home, system_apps, limits):
    if not any((apps / "oMLX.app").is_dir() for apps in (home / "Applications", system_apps)):
        return

    limits = limits.copy()
    context = limits.pop("ds4fContext", None)
    if context is not None:
        update_file(home / ".omlx/model_settings.json", {}, context)
    update_file(home / ".omlx/settings.json", limits)


def update_file(path, limits, context=None):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return

    with os.fdopen(fd, "rb") as source:
        merge_settings(path, source, limits, context)


def merge_settings(path, source, limits, context):
    original = os.fstat(source.fileno())
    if not stat.S_ISREG(original.st_mode) or original.st_uid != os.geteuid():
        raise ValueError("expected a user-owned regular file")
    contents = source.read()
    settings = json.loads(contents)
    if not isinstance(settings, dict):
        raise ValueError("expected a settings object")
    if context is not None:
        models = settings.get("models", {})
        if not isinstance(models, dict):
            raise ValueError("expected a model map")
        limits = {
            name: {"max_context_window": context}
            for name, model in models.items()
            if isinstance(model, dict) and model.get("model_alias") == "ds4f"
        }
        if not limits:
            return
    else:
        models = settings
    changed = stat.S_IMODE(original.st_mode) != 0o600
    for section, values in limits.items():
        current = models.setdefault(section, {})
        if not isinstance(current, dict):
            raise ValueError("expected a settings section")
        for key, value in values.items():
            if current.get(key) != value:
                current[key] = value
                changed = True
    if not changed:
        return

    fd, name = tempfile.mkstemp(dir=path.parent, prefix=".omlx-settings-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            if os.fstat(out.fileno()).st_gid != original.st_gid:
                os.fchown(out.fileno(), -1, original.st_gid)
            os.fchmod(out.fileno(), 0o600)
            json.dump(settings, out, indent=2, allow_nan=False)
            out.write("\n")
            out.flush()
            os.fsync(out.fileno())
        source.seek(0)
        same_contents = source.read() == contents
        try:
            current_file = path.lstat()
        except FileNotFoundError:
            return
        if not same_contents or revision(current_file) != revision(original):
            print("oMLX settings changed during activation. Deferring limits.", file=sys.stderr)
            return
        os.replace(name, path)
    finally:
        Path(name).unlink(missing_ok=True)


if __name__ == "__main__":
    try:
        apply_limits(Path.home(), Path("/Applications"), json.loads(sys.argv[1]))
    except (OSError, ValueError, RecursionError):
        sys.exit("Could not safely update oMLX settings.")
