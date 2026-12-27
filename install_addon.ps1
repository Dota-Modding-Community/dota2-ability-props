$ErrorActionPreference = "Stop"
$src = Split-Path -Parent $MyInvocation.MyCommand.Path
$dst = "C:\Program Files (x86)\Steam\steamapps\common\dota 2 beta\game\dota_addons\spell_probe"
New-Item -ItemType Directory -Force -Path $dst | Out-Null
Copy-Item (Join-Path $src "addoninfo.txt") $dst -Force
Copy-Item (Join-Path $src "resource") $dst -Recurse -Force
Copy-Item (Join-Path $src "scripts") $dst -Recurse -Force
Write-Output "Installed spell_probe addon to $dst"
