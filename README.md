# Dota2 Ability Properties

Capture _most_ `.vpcf` particles without REing them off of binaries.

## Why?

Research and to reduce particle spam without blindly guessing.

Sounds can also be captured, I wasn't interested yet.

Results are available in `result` branch.

## Flaws

- 54/128 heroes, maybe neutrals later
- Client may not render the scene, while still capturing it
- Some abilities aren't cast properly (co-dependent, multi-charge abilities)
- Some may need better scenarios, have missing interactions
- De/buffs aren't waited to end
- No death specific triggers
- Reset is best effort, some summons and de/buffs may leak (sort of intentional as it exposes some end triggers but on the wrong snapshots)
- No immortals, item specific interactions vfx
- Generics leak, aghanim receives etc

## Requirements, setup

Lua, Python/uv, [Source2Mcp](https://github.com/ValveResourceFormat/Source2Mcp), [dota2-docs](https://github.com/Dota-Modding-Community/dota2-docs) (for reference apis in markdown)

```powershell
.\install_addon.ps1
.\source2mcp.exe --port 13339

uv run probe_driver.py --hero npc_dota_hero_lina --modes base both
uv run --with vpk==1.4.0 probe_driver.py --hero npc_dota_hero_xxx

uv run batch_probe.py
```

### Files

- `effects/<hero>/<ability>.json` — per-ability particles by mode (`base`, `both`)
- `logs/probe_*.json` — raw dumps
- `batch_manifest.json` — hero/ability list + progress
- `scripts/vscripts/` — addon source; `addoninfo.txt` / `resource/`
- `install_addon.ps1` — copies addon to `game\dota_addons\spell_probe`
