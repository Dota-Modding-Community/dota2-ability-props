return {
    hero = "npc_dota_hero_winter_wyvern",
    abilities = {
        "winter_wyvern_arctic_burn",
        "winter_wyvern_splinter_blast",
        "winter_wyvern_cold_embrace",
        "winter_wyvern_eldwurms_edda",
        "winter_wyvern_winters_curse",
        {
            id = "__attack__",
            modes = { "base" },
            scenarios = { {
                name = "normal_attack",
                steps = {
                    { action = "order", actor = "hero", kind = "attack", target = "enemy" },
                    { action = "wait", time = 0.15 },
                    { action = "snapshot", label = "s0" },
                    { action = "wait", time = 0.2 },
                    { action = "snapshot", label = "s1" },
                    { action = "wait", time = 0.3 },
                    { action = "snapshot", label = "s2" },
                    { action = "wait", time = 0.5 },
                    { action = "snapshot", label = "s3" },
                },
            } },
        },
    },
    modes = { "base", "both" },
    start_wait = 0.6,
    snapshot_wait = 0.15,
    timescale = 1.0,
}
