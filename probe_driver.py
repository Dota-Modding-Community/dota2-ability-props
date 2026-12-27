"""Drive the spell_probe Dota 2 addon through Source2Mcp and capture particle dumps."""
import argparse
import json
import os
import re
import sys
import threading
import time
from datetime import datetime

DOTA_PAK01 = r"C:\Program Files (x86)\Steam\steamapps\common\dota 2 beta\game\dota\pak01_dir.vpk"

sys.path.insert(0, os.path.dirname(__file__))
import mcp_client

ROOT = os.path.dirname(__file__)
LOGS = os.path.join(ROOT, "logs")
DOTA_ADDON = r"C:\Program Files (x86)\Steam\steamapps\common\dota 2 beta\game\dota_addons\spell_probe"

DUMP_CMD = "cl_particles_dumplist particles; echo PROBE_DUMP_END"
PARTICLE_RE = re.compile(
    r"^\s*(particles/[^\s:]+\.vpcf): Age:\s*([-0-9.]+), asleep: (\w+) next sleep\s*([-0-9.]+) "
    r"NumActive:\s*(\d+), flags (\d+), Bounds Center: \(([^)]+)\) \((0x[0-9A-Fa-f]+)\)"
)


def parse_dump(lines):
    entries = []
    for line in lines:
        text = line.get("text", "")
        m = PARTICLE_RE.match(text)
        if not m:
            continue
        center = [float(x) for x in m.group(7).split(",")]
        entries.append({
            "path": m.group(1),
            "age": float(m.group(2)),
            "asleep": m.group(3) == "true",
            "next_sleep": float(m.group(4)),
            "num_active": int(m.group(5)),
            "flags": int(m.group(6)),
            "center": center,
            "ptr": m.group(8),
        })
    return entries


def discover_abilities(hero_npc):
    manifest = os.path.join(ROOT, "batch_manifest.json")
    if os.path.exists(manifest):
        data = json.load(open(manifest, encoding="utf-8"))
        for entry in data.get("heroes", []):
            if entry.get("hero") == hero_npc:
                return list(entry.get("abilities", []))
    try:
        import vpk
    except ImportError as e:
        raise RuntimeError("hero not in batch_manifest.json; run with: uv run --with vpk==1.4.0 python probe_driver.py --hero " + hero_npc) from e
    pak = vpk.open(DOTA_PAK01)
    raw = pak.get_file(f"scripts/npc/heroes/{hero_npc}.txt").read().decode("utf-8", "replace")
    found = []
    seen = set()
    for m in re.finditer(r'"Ability(\d)"\s+"([a-z0-9_]+)"', raw):
        num = int(m.group(1))
        aid = m.group(2)
        if num > 9 or aid in seen:
            continue
        if aid.startswith("special_bonus_") or aid in ("generic_hidden", "attribute_bonus", "dota_empty_ability"):
            continue
        if aid.endswith("_empty") or "_empty" in aid:
            continue
        seen.add(aid)
        found.append(aid)
    return found


def attack_entry():
    return {
        "id": "__attack__",
        "modes": ["base"],
        "scenarios": [
            {
                "name": "normal_attack",
                "steps": [
                    {"action": "order", "actor": "hero", "kind": "attack", "target": "enemy"},
                    {"action": "wait", "time": 0.15},
                    {"action": "snapshot", "label": "s0"},
                    {"action": "wait", "time": 0.20},
                    {"action": "snapshot", "label": "s1"},
                    {"action": "wait", "time": 0.30},
                    {"action": "snapshot", "label": "s2"},
                    {"action": "wait", "time": 0.50},
                    {"action": "snapshot", "label": "s3"},
                ],
            }
        ],
    }


def get_new_logs(cursor):
    # get_log is concurrent, so it can run while map is loading.
    try:
        lines = mcp_client.call_tool("get_log", {
            "after": cursor, "include_history": True, "contains": "SPELL_PROBE|", "last": 1000,
        })
    except TypeError:
        lines = []
    if not isinstance(lines, list):
        return [], cursor
    last = cursor
    for line in lines:
        seq = line.get("sequence", 0)
        if seq > last:
            last = seq
    return lines, last


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--hero", default=None)
    ap.add_argument("--abilities", nargs="*", default=None)
    ap.add_argument("--modes", nargs="*", default=None)
    ap.add_argument("--map", default="hero_demo_main")
    ap.add_argument("--addon", default="spell_probe")
    ap.add_argument("--hold", type=float, default=3.0)
    ap.add_argument("--pre-cast", type=float, default=0.6)
    ap.add_argument("--snapshot-wait", type=float, default=0.15)
    ap.add_argument("--timescale", type=float, default=1.0)
    ap.add_argument("--no-attack", action="store_true")
    ap.add_argument("--skip-launch", action="store_true")
    args = ap.parse_args()

    if args.hero:
        cfg_path = os.path.join(ROOT, "scripts", "vscripts", "probe_config.lua")
        hero_npc = args.hero if args.hero.startswith("npc_dota_hero_") else "npc_dota_hero_" + args.hero
        abilities = args.abilities if args.abilities else discover_abilities(hero_npc)
        cfg = {
            "hero": hero_npc,
            "abilities": abilities,
            "modes": args.modes or ["base", "both"],
            "start_wait": args.pre_cast,
            "snapshot_wait": args.snapshot_wait,
            "timescale": args.timescale,
        }
        lines = ["return {"]
        lines.append(f'    hero = {json.dumps(cfg["hero"])},')
        lines.append("    abilities = {")
        for a in cfg["abilities"]:
            lines.append(f"        {json.dumps(a)},")
        if not args.no_attack:
            atk = attack_entry()
            lines.append("        {")
            lines.append('            id = "__attack__",')
            lines.append('            modes = { "base" },')
            lines.append("            scenarios = { {")
            lines.append('                name = "normal_attack",')
            lines.append("                steps = {")
            for st in atk["scenarios"][0]["steps"]:
                parts = []
                for k, v in st.items():
                    if isinstance(v, str):
                        parts.append(f'{k} = {json.dumps(v)}')
                    elif isinstance(v, bool):
                        parts.append(f'{k} = {"true" if v else "false"}')
                    elif isinstance(v, (int, float)):
                        parts.append(f'{k} = {v}')
                lines.append("                    { " + ", ".join(parts) + " },")
            lines.append("                },")
            lines.append("            } },")
            lines.append("        },")
        lines.append("    },")
        lines.append("    modes = { " + ", ".join(json.dumps(m) for m in cfg["modes"]) + " },")
        lines.append(f"    start_wait = {cfg['start_wait']},")
        lines.append(f"    snapshot_wait = {cfg['snapshot_wait']},")
        lines.append(f"    timescale = {cfg['timescale']},")
        lines.append("}")
        text = "\n".join(lines) + "\n"
        open(cfg_path, "w", encoding="utf-8", newline="\n").write(text)
        os.makedirs(os.path.join(DOTA_ADDON, "scripts", "vscripts"), exist_ok=True)
        open(os.path.join(DOTA_ADDON, "scripts", "vscripts", "probe_config.lua"), "w", encoding="utf-8", newline="\n").write(text)

    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    out_path = os.path.join(LOGS, f"probe_{stamp}.json")
    os.makedirs(LOGS, exist_ok=True)

    if not args.skip_launch:
        # If a Dota process from a previous run is still up, quit it through MCP.
        try:
            mcp_client.call_tool("quit", {})
        except Exception:
            pass
        print("launching dota2...", flush=True)
        print(mcp_client.call_tool("launch", {"game": "dota2", "width": 1280, "height": 720, "setup": True}), flush=True)

    cur = mcp_client.call_tool("get_log", {"last": 1, "include_history": True})
    cursor = cur[-1]["sequence"] if cur else 0
    print("log cursor", cursor, flush=True)

    map_error = {}
    def load_map():
        try:
            r = mcp_client.call_tool("map", {"map": args.map, "addon": args.addon, "setup": True})
            print("map loaded:", r, flush=True)
        except Exception as e:
            map_error["error"] = repr(e)
            print("map error:", e, flush=True)

    t = threading.Thread(target=load_map, daemon=True)
    t.start()

    casts = []
    pending_dumps = []
    done = False
    deadline = time.time() + 900
    last_poll_print = 0

    while time.time() < deadline and not done:
        lines, cursor = get_new_logs(cursor)
        for line in lines:
            text = line.get("text", "")
            if "SPELL_PROBE|SCENARIO_BEGIN|" in text:
                parts = text.strip().split("|")
                if len(parts) >= 5:
                    mode, ability, scenario = parts[2], parts[3], parts[4]
                    rec = {"mode": mode, "ability": ability, "scenario": scenario, "marker_seq": line["sequence"], "marker_time": line["time"], "dumps": []}
                    casts.append(rec)
                    now = time.monotonic()
                    pending_dumps.append((now + 0.02, len(casts) - 1, "baseline"))
                    print(f"scenario {mode}/{ability}/{scenario}", flush=True)
            elif "SPELL_PROBE|SNAPSHOT|" in text:
                parts = text.strip().split("|")
                if len(parts) >= 6:
                    mode, ability, scenario, label = parts[2], parts[3], parts[4], parts[5]
                    rec_idx = None
                    for i in range(len(casts) - 1, -1, -1):
                        r = casts[i]
                        if r["mode"] == mode and r["ability"] == ability and r["scenario"] == scenario:
                            rec_idx = i
                            break
                    if rec_idx is not None:
                        pending_dumps.append((time.monotonic() + 0.02, rec_idx, label))
            elif "SPELL_PROBE|ALL_DONE" in text:
                print("ALL_DONE", flush=True)
                done = True
            elif "SPELL_PROBE|ERROR|" in text:
                print("ADDON ERROR:", text, flush=True)
            elif "SPELL_PROBE|MISSING_ABILITY|" in text:
                print("missing:", text, flush=True)
            elif "SPELL_PROBE|CAST_ERROR|" in text:
                print("cast error:", text, flush=True)

        now = time.monotonic()
        due = [p for p in pending_dumps if p[0] <= now]
        pending_dumps = [p for p in pending_dumps if p[0] > now]
        if due:
            due.sort()
            dtime, ci, idx = due[0]
            pending_dumps.extend(due[1:])
            try:
                reply = mcp_client.call_tool("console", {"commands": DUMP_CMD, "quiet_seconds": 0, "max_lines": 1000})
                dump_lines = reply.get("lines", [])
                entries = parse_dump(dump_lines)
                label = due[0][2]
                casts[ci]["dumps"].append({"at": label, "entries": entries, "raw": [l.get("text", "") for l in dump_lines]})
                recent = sorted({e["path"] for e in entries if e["age"] <= 3.0})
                print(f"  dump {label} for {casts[ci]['mode']}/{casts[ci]['ability']}/{casts[ci]['scenario']}: {len(entries)} entries, {len(recent)} recent", flush=True)
            except Exception as e:
                print("  dump error:", e, flush=True)

        if t.is_alive() is False and not casts and "error" in map_error:
            print("map failed, stopping", flush=True)
            break

        if now - last_poll_print > 5:
            last_poll_print = now
            if t.is_alive():
                print("waiting for map...", flush=True)
            elif not done:
                print("waiting for addon...", flush=True)
        time.sleep(0.02)

    result = {"casts": casts, "map_error": map_error.get("error"), "finished": done, "end_cursor": cursor}
    with open(out_path, "w", encoding="utf-8") as f:
        json.dump(result, f, indent=1)
    print("saved", out_path, "casts", len(casts), "finished", done, flush=True)


if __name__ == "__main__":
    main()
