#!/usr/bin/env python3
"""
==============================================================================
AGY (Antigravity CLI) Custom Statusline Renderer
==============================================================================

Overview:
  Renders a real-time, responsive status bar in the Antigravity CLI (agy).
  - Left side : Brand (AGY/AGYB/AGYC/...) · Model name + Git branch + [yolo] + [mode]
  - Right side: Two model groups per Antigravity's latest quota policy:
                  1. GEMINI MODELS (5h & Weekly)
                  2. CLAUDE AND GPT MODELS (5h & Weekly)
                with recharge countdowns in parentheses + Context usage (%).

Responsive Layout:
  - Wide terminals  : Single-line two-sided layout.
  - Medium terminals: Clean 2-line layout (Identity + Ctx on line 1, Quotas on line 2).
  - Mobile / narrow : Automatic multi-line wrapping so every element (model, branch,
                      mode, both quota groups, and context) stays visible without
                      mid-token wrapping or truncation of quotas/context.
==============================================================================
"""

from datetime import datetime, timezone
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import unicodedata


def strip_ansi(s: str) -> str:
    """Strip ANSI color and formatting escape sequences."""
    return re.sub(r"\x1B\[[0-9;]*[a-zA-Z]", "", s)


def str_width(s: str) -> int:
    """Calculate the printable terminal column width of a string."""
    clean = strip_ansi(s)
    w = 0
    for c in clean:
        if unicodedata.east_asian_width(c) in ("W", "F") or ord(c) > 0x2000:
            w += 2
        else:
            w += 1
    return w


def _ps_field(pid: int, field: str) -> str:
    try:
        result = subprocess.run(
            ["ps", "-p", str(pid), "-ww", "-o", f"{field}="],
            capture_output=True,
            text=True,
            timeout=0.5,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return ""
    if result.returncode != 0:
        return ""
    return result.stdout.strip()


def iter_ancestors_darwin():
    """Yield (comm, argv) for each parent process up to pid 1 (macOS)."""
    pid = os.getppid()
    while pid > 1:
        comm = _ps_field(pid, "comm")
        command = _ps_field(pid, "command")
        argv: list[str] = []
        if command:
            try:
                argv = shlex.split(command)
            except ValueError:
                argv = [command]
        elif comm:
            argv = [comm]
        yield comm, argv

        ppid_s = _ps_field(pid, "ppid")
        if not ppid_s:
            break
        try:
            pid = int(ppid_s.split()[0])
        except ValueError:
            break


def iter_ancestors():
    """Yield (comm, argv) for each parent process up to pid 1."""
    if sys.platform == "darwin":
        yield from iter_ancestors_darwin()
        return

    pid = os.getppid()
    while pid > 1:
        try:
            with open(f"/proc/{pid}/cmdline", "rb") as f:
                argv = [
                    p.decode("utf-8", "ignore") for p in f.read().split(b"\x00") if p
                ]
            try:
                with open(f"/proc/{pid}/comm") as f:
                    comm = f.read().strip()
            except OSError:
                comm = ""
            yield comm, argv
            with open(f"/proc/{pid}/stat") as f:
                pid = int(f.read().split()[3])
        except OSError:
            break


def check_yolo_mode_from_proc() -> bool:
    """Check if agy parent process was launched with --dangerously-skip-permissions."""
    keys = (
        "dangerously-skip-permissions",
        "skip-permissions",
        "--yolo",
        "--solo",
    )
    for _, argv in iter_ancestors():
        cmd = " ".join(argv)
        if any(k in cmd for k in keys):
            return True
    return False


def get_brand_from_bin_name() -> str:
    """Detect the `agy*` command name from ancestor processes and format as brand."""
    env_brand = os.environ.get("AGY_CLI_BRAND", "").strip()
    if env_brand:
        return env_brand.upper()

    matched = None
    for comm, argv in iter_ancestors():
        candidates = []
        if argv:
            candidates.append(os.path.basename(argv[0].rstrip("/")))
        if comm:
            candidates.append(comm)

        agy_name = next(
            (
                name
                for name in candidates
                if name.startswith("agy") and not name.startswith("agy-statusline")
            ),
            None,
        )
        if agy_name:
            matched = agy_name
        elif matched is not None:
            break

    return (matched or "agy").upper()


def get_git_branch(data: dict) -> tuple[str, bool]:
    """Resolve current VCS branch and dirty state from payload or workspace git repo."""
    vcs = data.get("vcs") or {}
    branch = str(vcs.get("branch") or "").strip()
    dirty = vcs.get("dirty")

    ws = data.get("workspace") or {}
    work_dir = ws.get("current_dir") or ws.get("project_dir") or data.get("cwd") or ""

    if not branch and work_dir and os.path.isdir(work_dir):
        try:
            res = subprocess.run(
                ["git", "-C", work_dir, "rev-parse", "--abbrev-ref", "HEAD"],
                capture_output=True,
                text=True,
                timeout=0.25,
            )
            if res.returncode == 0:
                branch = res.stdout.strip()
                if branch == "HEAD":
                    sha = subprocess.run(
                        ["git", "-C", work_dir, "rev-parse", "--short", "HEAD"],
                        capture_output=True,
                        text=True,
                        timeout=0.25,
                    )
                    if sha.returncode == 0:
                        branch = sha.stdout.strip()
        except Exception:
            pass

    if branch and dirty is None and work_dir and os.path.isdir(work_dir):
        try:
            st = subprocess.run(
                [
                    "git",
                    "--no-optional-locks",
                    "-C",
                    work_dir,
                    "status",
                    "--porcelain",
                    "--untracked-files=no",
                ],
                capture_output=True,
                text=True,
                timeout=0.2,
            )
            if st.returncode == 0:
                dirty = bool(st.stdout.strip())
        except Exception:
            dirty = False

    return branch, bool(dirty)


def get_color(pct: int) -> str:
    if pct >= 50:
        return "\033[32m"  # Green
    if pct >= 20:
        return "\033[33m"  # Yellow
    return "\033[31m"  # Red


def get_reset_secs(q_item: dict) -> int:
    """Extract remaining reset countdown in seconds."""
    if not q_item:
        return 0
    secs = q_item.get("reset_in_seconds", 0)
    if secs and secs > 0:
        return int(secs)
    rt = q_item.get("reset_time")
    if rt:
        try:
            dt = datetime.fromisoformat(rt.replace("Z", "+00:00"))
            now = datetime.now(timezone.utc)
            diff = int((dt - now).total_seconds())
            return max(0, diff)
        except Exception:
            pass
    return 0


def fmt_time(secs: int, mode: str = "full") -> str:
    """Format seconds into concise countdown string."""
    if not secs or secs <= 0 or mode == "none":
        return ""
    d = secs // 86400
    h = (secs % 86400) // 3600
    m = (secs % 3600) // 60
    if mode == "compact":
        if d > 0:
            return f"{d}d"
        if h > 0:
            return f"{h}h"
        return f"{m}m"
    if d > 0:
        return f"{d}d{h}h" if h > 0 else f"{d}d"
    if h > 0:
        return f"{h}h{m}m" if m > 0 else f"{h}h"
    return f"{m}m"


def is_active_fraction_bucket(bucket: object) -> bool:
    """Return True when bucket is a non-disabled dict with remaining_fraction."""
    return (
        isinstance(bucket, dict)
        and not bucket.get("disabled")
        and bucket.get("remaining_fraction") is not None
    )


def format_bucket(label: str, bucket: dict, time_mode: str) -> str:
    """Format a single fraction-based quota bucket with color and reset countdown."""
    if not is_active_fraction_bucket(bucket):
        return ""
    pct = max(0, min(100, int(round(float(bucket["remaining_fraction"]) * 100))))
    color = get_color(pct)
    t_str = fmt_time(get_reset_secs(bucket), time_mode)
    t_part = f" \033[2m({t_str})\033[0m" if t_str else ""
    prefix = f"{label}: " if label else ""
    return f"{color}{prefix}{pct}%\033[0m{t_part}"


def format_group(
    title: str,
    five_hour: object,
    weekly: object,
    time_mode: str,
    split_buckets: bool = False,
) -> list[str]:
    """Format a model group's 5h and weekly buckets into one or two segments."""
    segs = []
    if is_active_fraction_bucket(five_hour):
        segs.append(format_bucket("5h", five_hour, time_mode))
    if is_active_fraction_bucket(weekly):
        segs.append(format_bucket("Wk", weekly, time_mode))
    if not segs:
        return []
    if split_buckets and len(segs) == 2:
        return [f"{title} {segs[0]}", segs[1]]
    return [f"{title} {' '.join(segs)}"]


def build_quota_parts(
    quota: dict,
    time_mode: str,
    label_style: str = "full",
    split_buckets: bool = False,
) -> list[str]:
    """Build formatted quota segments for GEMINI MODELS and CLAUDE AND GPT MODELS."""
    if label_style == "full":
        gem_title = "⚡ Gemini"
        p3_title = "🤖 Claude/GPT"
    elif label_style == "short":
        gem_title = "⚡ Gem"
        p3_title = "🤖 Cld/GPT"
    else:
        gem_title = "⚡ Gem"
        p3_title = "🤖 C/G"

    parts = []
    parts.extend(
        format_group(
            gem_title,
            quota.get("gemini-5h"),
            quota.get("gemini-weekly"),
            time_mode,
            split_buckets=split_buckets,
        )
    )
    parts.extend(
        format_group(
            p3_title,
            quota.get("3p-5h"),
            quota.get("3p-weekly"),
            time_mode,
            split_buckets=split_buckets,
        )
    )

    # Positive AI credits overage balance if present
    for key in sorted(quota):
        if key in ("gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"):
            continue
        bucket = quota[key]
        if (
            isinstance(bucket, dict)
            and not bucket.get("disabled")
            and bucket.get("remaining_amount") is not None
        ):
            try:
                amt = float(bucket["remaining_amount"])
            except (TypeError, ValueError):
                amt = 0.0
            if amt > 0:
                parts.append(f"\033[36m💳 Cr: {amt:g}\033[0m")

    return parts


def parse_mode_info(data: dict) -> tuple[bool, str, str, str]:
    """Determine yolo flag and cycle/working mode badge."""
    raw_cycle_mode = str(data.get("cycle_mode") or "").lower()
    raw_mode = str(data.get("mode") or data.get("agent_mode") or "").lower()
    all_mode_str = f"{raw_cycle_mode} {raw_mode}".strip()

    is_yolo = check_yolo_mode_from_proc() or any(
        k in all_mode_str
        for k in ["solo", "yolo", "danger", "skip-perm", "bypass-review", "autonomous"]
    )

    if "plan" in all_mode_str:
        return is_yolo, "plan", "\033[34m", "🎯"
    if "ask-edits" in all_mode_str:
        return is_yolo, "edit:ask", "\033[33m", "✍️"
    if "accept-edits" in all_mode_str or "edit" in all_mode_str:
        return is_yolo, "edit", "\033[33m", "✍️"
    if raw_cycle_mode and raw_cycle_mode not in ["bypass-review", "accept-edits"]:
        return is_yolo, raw_cycle_mode, "\033[2m", "⚙️"
    return is_yolo, "", "", ""


def build_left_tokens(
    brand: str,
    raw_model_name: str,
    branch: str,
    is_dirty: bool,
    is_yolo: bool,
    mode_text: str,
    mode_color: str,
    mode_icon: str,
    model_mode: str,
    tags: str,
    max_branch_len: int = 0,
) -> list[str]:
    """Return ordered identity/branch/mode tokens for the left side."""
    m_name = raw_model_name
    if model_mode == "clean":
        m_name = m_name.replace("Gemini ", "").replace("Claude ", "")

    tokens = [f"\033[36m{brand} · {m_name}\033[0m"]

    if branch:
        b_disp = branch
        if max_branch_len > 3 and len(b_disp) > max_branch_len:
            b_disp = b_disp[: max_branch_len - 1] + "…"
        dirty_mark = "\033[33m*\033[0m" if is_dirty else ""
        tokens.append(f"\033[94m🌿 {b_disp}\033[0m{dirty_mark}")

    if tags == "compact":
        if is_yolo:
            tokens.append("\033[35m🚀 yolo\033[0m")
        if mode_text:
            tokens.append(f"{mode_color}{mode_icon} {mode_text}\033[0m")
    else:
        if is_yolo:
            tokens.append("\033[35m🚀 [yolo]\033[0m")
        if mode_text:
            tokens.append(f"{mode_color}{mode_icon} [{mode_text}]\033[0m")

    return tokens


def format_ctx(used_pct: object, compact: bool = False) -> str:
    """Format context window usage percentage."""
    if used_pct is None:
        return ""
    try:
        val = float(used_pct)
    except (TypeError, ValueError):
        return ""
    if compact:
        return f"\033[35m📊 {val:.0f}%\033[0m"
    return f"\033[35m📊 Ctx: {val:.1f}%\033[0m"


def wrap_tokens(tokens: list[str], max_width: int, sep: str = "  ") -> list[str]:
    """Greedily pack tokens into lines so no line exceeds max_width."""
    lines = []
    current = ""
    sep_w = str_width(sep)
    for tok in tokens:
        if not tok:
            continue
        if not current:
            current = tok
            continue
        if str_width(current) + sep_w + str_width(tok) <= max_width:
            current = f"{current}{sep}{tok}"
        else:
            lines.append(current)
            current = tok
    if current:
        lines.append(current)
    return lines


def main():
    try:
        raw = sys.stdin.read()
        if not raw.strip():
            return
        data = json.loads(raw)
    except Exception:
        return

    term_width = data.get("terminal_width")
    if not term_width or term_width <= 0:
        term_width = shutil.get_terminal_size((80, 20)).columns

    model_info = data.get("model") or {}
    raw_model_name = model_info.get("display_name") or model_info.get("id") or "AGY"
    effort = str(model_info.get("effort") or "").strip().lower()
    if effort and not re.search(r"\([^)]+\)\s*$", raw_model_name):
        effort_lbl = {"xhigh": "XHigh"}.get(effort, effort.capitalize())
        raw_model_name = f"{raw_model_name} ({effort_lbl})"

    brand = get_brand_from_bin_name()
    branch, is_dirty = get_git_branch(data)
    is_yolo, mode_text, mode_color, mode_icon = parse_mode_info(data)

    quota = data.get("quota") or {}
    ctx = data.get("context_window") or {}
    used_pct = ctx.get("used_percentage")

    # 1. Single-line layout (wide terminals) — always keep effort level, quotas, and context
    single_line_strategies = [
        # (time_mode, label_style, model_mode, tags, branch_cap, sep)
        ("full",    "full",  "full",  "full",    0,  "normal"),
        ("full",    "short", "full",  "full",    24, "compact"),
        ("full",    "short", "clean", "full",    20, "compact"),
        ("compact", "short", "clean", "full",    16, "compact"),
        ("compact", "tiny",  "clean", "compact", 14, "tight"),
    ]

    for time_mode, label_style, model_mode, tags, branch_cap, sep_style in single_line_strategies:
        l_tokens = build_left_tokens(
            brand,
            raw_model_name,
            branch,
            is_dirty,
            is_yolo,
            mode_text,
            mode_color,
            mode_icon,
            model_mode,
            tags,
            branch_cap,
        )
        left = (" " if tags == "compact" else "  ").join(l_tokens)

        right_items = build_quota_parts(quota, time_mode, label_style=label_style)
        ctx_str = format_ctx(used_pct, compact=(tags == "compact"))
        if ctx_str:
            right_items.append(ctx_str)

        if sep_style == "normal":
            sep = "  \033[2m|\033[0m  "
        elif sep_style == "compact":
            sep = " \033[2m|\033[0m "
        else:
            sep = " "
        right = sep.join(right_items)

        l_len = str_width(left)
        r_len = str_width(right)
        if l_len + (1 + r_len if right else 0) <= term_width:
            pad = max(1, term_width - l_len - r_len) if right else 0
            print(f"{left}{' ' * pad}{right}" if right else left)
            return

    # 2. Two-line layout (medium terminals) — Identity + Ctx on line 1, Quotas on line 2
    for m_mode, tags, branch_cap in [
        ("full",  "full",    24),
        ("clean", "full",    20),
        ("clean", "compact", 14),
    ]:
        l_tokens = build_left_tokens(
            brand,
            raw_model_name,
            branch,
            is_dirty,
            is_yolo,
            mode_text,
            mode_color,
            mode_icon,
            m_mode,
            tags,
            branch_cap,
        )
        l1_left = (" " if tags == "compact" else "  ").join(l_tokens)
        l1_right = format_ctx(used_pct, compact=(tags == "compact"))
        l1_needed = str_width(l1_left) + (1 + str_width(l1_right) if l1_right else 0)
        if l1_needed > term_width:
            continue

        for time_mode, label_style, sep in [
            ("full",    "full",  "  \033[2m|\033[0m  "),
            ("full",    "short", "  \033[2m|\033[0m  "),
            ("compact", "short", " \033[2m|\033[0m "),
            ("compact", "tiny",  "  "),
        ]:
            q_parts = build_quota_parts(quota, time_mode, label_style=label_style)
            line2 = sep.join(q_parts)
            if str_width(line2) <= term_width:
                pad = max(1, term_width - str_width(l1_left) - str_width(l1_right)) if l1_right else 0
                line1 = f"{l1_left}{' ' * pad}{l1_right}" if l1_right else l1_left
                print(f"{line1}\n{line2}" if line2 else line1)
                return

    # 3. Mobile / narrow multi-line wrapping — preserve all info without overflow
    branch_cap = max(10, term_width - 26)
    l_tokens = build_left_tokens(
        brand,
        raw_model_name,
        branch,
        is_dirty,
        is_yolo,
        mode_text,
        mode_color,
        mode_icon,
        model_mode="clean",
        tags="compact",
        max_branch_len=branch_cap,
    )
    lines = wrap_tokens(l_tokens, term_width, sep=" ")

    # Pick most readable quota format whose groups (or split buckets) fit term_width
    q_parts = []
    for time_mode, label_style, split in [
        ("full",    "short", False),
        ("compact", "short", False),
        ("compact", "tiny",  False),
        ("compact", "tiny",  True),
    ]:
        q_parts = build_quota_parts(
            quota, time_mode, label_style=label_style, split_buckets=split
        )
        if all(str_width(p) <= term_width for p in q_parts):
            break

    ctx_str = format_ctx(used_pct, compact=False)
    if ctx_str and str_width(ctx_str) > term_width:
        ctx_str = format_ctx(used_pct, compact=True)
    if ctx_str:
        q_parts.append(ctx_str)

    lines.extend(wrap_tokens(q_parts, term_width, sep="  "))
    print("\n".join(lines))


if __name__ == "__main__":
    main()
