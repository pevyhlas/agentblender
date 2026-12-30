"""Portable studio choices. Linear RGB; coordinates in tile units."""


def studio_settings(view="study", lighting="soft", material="plain"):
    cameras = {"study": ((2, -4, 7), 3.8), "icon": ((0, 0, 7), 2.5),
               "raised": ((-3, -4, 8), 4.2)}
    lights = {"soft": ((-3, -2, 4), 480, 3), "raking": ((-4, 1, 2), 520, 1.5),
              "broad": ((1, -2, 5), 650, 5)}
    finishes = {"plain": None, "clay": ((.52, .22, .09), 0., .72),
                "brass": ((.68, .39, .09), .72, .29),
                "slate": ((.08, .14, .21), .12, .48)}
    for key, choices in ((view, cameras), (lighting, lights), (material, finishes)):
        if not isinstance(key, str) or key not in choices:
            raise ValueError(f"Expected a preset from {sorted(choices)}")
    return cameras[view], lights[lighting], finishes[material]


def relief_profile(name):
    profiles = {"rounded": (.75, .12), "cut": (.15, .16), "low": (.5, .05)}
    if not isinstance(name, str) or name not in profiles:
        raise ValueError(f"Expected a relief profile from {sorted(profiles)}")
    return profiles[name]
