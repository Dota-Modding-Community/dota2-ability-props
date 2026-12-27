"""Run batch manifest heroes and save per-ability particle effect lists."""
import argparse
import json
import os
import subprocess
import sys
import time
from datetime import datetime

ROOT = os.path.dirname(os.path.abspath(__file__))
REPO = ROOT
MANIFEST = os.path.join(ROOT, "batch_manifest.json")
LOGS = os.path.join(ROOT, "logs")
EFFECTS = os.path.join(ROOT, "effects")
DRIVER = os.path.join(ROOT, "probe_driver.py")
import mcp_client


def particle_paths_for_cast(cast):
    """Return unique particle paths first seen relative to this cast's baseline."""
    base_dumps = [d for d in cast.get("dumps", []) if d.get("at") == "baseline"]
    base = set()
    for d in base_dumps:
        for e in d.get("entries", []):
            base.add((e.get("ptr"), e.get("path")))
    paths = set()
    occurrences = {}
    for d in cast.get("dumps", []):
        if d.get("at") == "baseline":
            continue
        for e in d.get("entries", []):
            key = (e.get("ptr"), e.get("path"))
            if key in base:
                continue
            age = e.get("age", 0)
            if age < -0.01 or age > 3.0:
                continue
            path = e.get("path")
            if not path or not path.startswith("particles/"):
                continue
            paths.add(path)
            occurrences.setdefault(path, []).append({
                "at": d.get("at"), "age": age, "ptr": e.get("ptr"),
                "num_active": e.get("num_active"),
            })
    return sorted(paths), occurrences


def save_hero_effects(hero, probe_path):
    data = json.load(open(probe_path, encoding="utf-8"))
    out_dir = os.path.join(EFFECTS, hero.replace("npc_dota_hero_", ""))
    os.makedirs(out_dir, exist_ok=True)
    hero_file = os.path.join(out_dir, "hero.json")
    if os.path.exists(hero_file):
        hero_out = json.load(open(hero_file, encoding="utf-8"))
    else:
        hero_out = {"hero": hero, "abilities": {}}
    hero_out["generated_at"] = datetime.now().isoformat(timespec="seconds")
    hero_out["source_probe"] = os.path.relpath(probe_path, REPO)
    choices = hero_out.setdefault("probes", [])
    if hero_out["source_probe"] not in choices:
        choices.append(hero_out["source_probe"])
    abilities = hero_out.setdefault("abilities", {})
    for cast in data.get("casts", []):
        ability = cast.get("ability") or "unknown"
        mode = cast.get("mode") or "base"
        scenario = cast.get("scenario") or "default"
        paths, occ = particle_paths_for_cast(cast)
        ab = abilities.setdefault(ability, {"ability": ability, "modes": {}})
        md = ab["modes"].setdefault(mode, {"scenarios": {}, "particles": []})
        md["scenarios"][scenario] = {
            "particles": paths,
            "particle_count": len(paths),
            "occurrences": occ,
            "source_probe": hero_out["source_probe"],
        }
        md["particles"] = sorted(set(md["particles"]) | set(paths))
    # aggregate all modes per ability
    for ab in abilities.values():
        allp = set()
        for md in ab["modes"].values():
            allp.update(md.get("particles", []))
        ab["particles"] = sorted(allp)
        ab["particle_count"] = len(allp)
    with open(hero_file, "w", encoding="utf-8") as f:
        json.dump(hero_out, f, indent=1)
    # one file per ability
    for ability, ab in abilities.items():
        safe = ability.replace("/", "_").replace("\\", "_")
        fn = os.path.join(out_dir, f"{safe}.json")
        with open(fn, "w", encoding="utf-8") as f:
            json.dump({
                "hero": hero,
                "ability": ability,
                "generated_at": hero_out["generated_at"],
                "source_probes": hero_out.get("probes", []),
                "particle_count": ab["particle_count"],
                "particles": ab["particles"],
                "modes": ab["modes"],
            }, f, indent=1)
    return hero_out


def refresh_index(manifest):
    idx = {}
    for entry in manifest["heroes"]:
        hero = entry["hero"]
        hero_file = os.path.join(EFFECTS, hero.replace("npc_dota_hero_", ""), "hero.json")
        if os.path.exists(hero_file):
            d = json.load(open(hero_file, encoding="utf-8"))
            idx[hero] = {
                "status": entry.get("status"),
                "source_probe": d.get("source_probe"),
                "abilities": {a: {"particles": v.get("particle_count", 0),
                                   "modes": list(v.get("modes", {}).keys())}
                              for a, v in d.get("abilities", {}).items()},
            }
    os.makedirs(EFFECTS, exist_ok=True)
    with open(os.path.join(EFFECTS, "index.json"), "w", encoding="utf-8") as f:
        json.dump(idx, f, indent=1)


def run_driver(hero, manifest, args, fresh):
    cmd = [sys.executable, DRIVER, "--hero", hero, "--modes", *manifest["modes"],
           "--timescale", str(manifest.get("timescale", 1.0)),
           "--snapshot-wait", str(manifest.get("snapshot_wait", 0.15))]
    entry = next((h for h in manifest.get("heroes", []) if h.get("hero") == hero), None)
    if entry and entry.get("abilities"):
        cmd += ["--abilities", *entry["abilities"]]
    if not fresh:
        cmd.append("--skip-launch")
    if not manifest.get("include_attack", True):
        cmd.append("--no-attack")
    before = set(os.listdir(LOGS)) if os.path.isdir(LOGS) else set()
    p = subprocess.run(cmd, cwd=REPO, text=True, capture_output=True)
    after = set(os.listdir(LOGS)) if os.path.isdir(LOGS) else set()
    new = sorted(after - before)
    probe_path = None
    for n in reversed(new):
        if n.startswith("probe_") and n.endswith(".json"):
            probe_path = os.path.join(LOGS, n)
            break
    return p, probe_path


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--hero", action="append", default=None)
    ap.add_argument("--limit", type=int, default=None)
    ap.add_argument("--fresh", action="store_true", help="launch a fresh Dota process for each hero")
    ap.add_argument("--modes", nargs="*", default=None)
    args = ap.parse_args()

    manifest = json.load(open(MANIFEST, encoding="utf-8"))
    run_modes = args.modes or manifest["modes"]
    desired_modes = manifest["modes"]
    selected = manifest["heroes"]
    if args.hero:
        wanted = set(h if h.startswith("npc_dota_hero_") else "npc_dota_hero_" + h for h in args.hero)
        selected = [h for h in selected if h["hero"] in wanted]
    else:
        selected = [h for h in selected if h.get("status") not in ("done", "deferred")]
    selected = [h for h in selected if not set(run_modes).issubset(set(h.get("completed_modes", [])))]
    if args.limit:
        selected = selected[:args.limit]

    def dota_alive():
        try:
            mcp_client.call_tool("get_log", {"last": 1})
            return True
        except Exception:
            return False

    effects_ok = 0
    for entry in selected:
        hero = entry["hero"]
        print(f"=== {hero} ===", flush=True)
        run_manifest = dict(manifest)
        run_manifest["modes"] = run_modes
        need_fresh = args.fresh or not dota_alive()
        p, probe_path = run_driver(hero, run_manifest, args, need_fresh)
        if not probe_path:
            print("  no probe output; stderr:", p.stderr[-500:], flush=True)
            entry["status"] = "failed"
            entry["error"] = "no probe json"
            continue
        try:
            hero_out = save_hero_effects(hero, probe_path)
        except Exception as e:
            print("  parse/save failed:", e, flush=True)
            entry["status"] = "failed"
            entry["error"] = repr(e)
            continue
        completed = set(entry.get("completed_modes", [])) | set(run_modes)
        entry["completed_modes"] = sorted(completed)
        entry["log"] = os.path.relpath(probe_path, REPO)
        entry.setdefault("probes", []).append(entry["log"])
        entry["error"] = None
        entry["status"] = "done" if set(desired_modes).issubset(completed) else "partial"
        n_ab = len(hero_out["abilities"])
        n_particles = sum(a["particle_count"] for a in hero_out["abilities"].values())
        print(f"  saved {n_ab} abilities, {n_particles} total per-ability particle paths -> {entry['log']}", flush=True)
        effects_ok += 1
        with open(MANIFEST, "w", encoding="utf-8") as f:
            json.dump(manifest, f, indent=2)
            f.write("\n")
        refresh_index(manifest)
    refresh_index(manifest)
    print(f"done: {effects_ok}/{len(selected)} heroes", flush=True)


if __name__ == "__main__":
    main()
