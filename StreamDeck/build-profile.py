#!/usr/bin/env python3
"""Builds `PhotoSweep Plus.streamDeckProfile` for Elgato Stream Deck + (Model 20GBD9901, DeviceType 7)."""

import json
import os
import sys
import uuid
import zipfile

# Verified Elgato Stream Deck V2 profile folder encoding (values 0..28, 30, 31 avoid the unknown slot 29).
ELGATO_ALPH = {
    **{i: str(i) for i in range(10)},
    **{10 + i: chr(ord("A") + i) for i in range(19)},  # 10..28 -> A..S
    30: "V",
    31: "W",
}


def encode_page_id(u: uuid.UUID) -> str:
    bits = "".join(f"{b:08b}" for b in u.bytes) + "00"
    chars = []
    for i in range(0, 130, 5):
        v = int(bits[i : i + 5], 2)
        if v not in ELGATO_ALPH:
            raise ValueError(f"UUID {u} contains unverified 5-bit slot {v}")
        chars.append(ELGATO_ALPH[v])
    return "".join(chars) + "Z"


def find_safe_uuid(seed: str) -> tuple[uuid.UUID, str]:
    n = 0
    while True:
        u = uuid.uuid5(uuid.NAMESPACE_DNS, f"photosweep.streamdeck.{seed}.{n}")
        try:
            return u, encode_page_id(u)
        except ValueError:
            n += 1


def make_action(uuid_str: str, name: str, action_id_seed: str) -> dict:
    return {
        "ActionID": str(uuid.uuid5(uuid.NAMESPACE_DNS, action_id_seed)),
        "LinkedTitle": True,
        "Name": name,
        "Settings": {},
        "State": 0,
        "States": [
            {
                "FontFamily": "",
                "FontSize": 10,
                "FontStyle": "",
                "FontUnderline": False,
                "OutlineThickness": 2,
                "ShowTitle": False,
                "TitleAlignment": "middle",
                "TitleColor": "#ffffff",
            }
        ],
        "UUID": uuid_str,
    }


def main() -> None:
    out_path = sys.argv[1] if len(sys.argv) > 1 else "StreamDeck/dev.photosweep.deck.sdPlugin/PhotoSweep Plus.streamDeckProfile"
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)

    root_uuid = str(uuid.uuid5(uuid.NAMESPACE_DNS, "photosweep.streamdeck.profile.root")).upper()
    main_uuid, main_dir = find_safe_uuid("page.main")
    default_uuid, default_dir = find_safe_uuid("page.default")

    root_manifest = {
        "Device": {"Model": "20GBD9901", "UUID": ""},
        "Name": "PhotoSweep Plus",
        "Pages": {
            "Current": str(main_uuid),
            "Default": str(default_uuid),
            "Pages": [str(main_uuid)],
        },
        "Version": "2.0",
    }

    keypad_actions = {
        "0,0": make_action("dev.photosweep.deck.smartkey1", "Smart Key 1 · Keep (F)", "ps.k1"),
        "1,0": make_action("dev.photosweep.deck.smartkey2", "Smart Key 2 · Primary Clean / HEVC", "ps.k2"),
        "2,0": make_action("dev.photosweep.deck.smartkey3", "Smart Key 3 · Move & Delete (R)", "ps.k3"),
        "3,0": make_action("dev.photosweep.deck.smartkey4", "Smart Key 4 · Delete (X)", "ps.k4"),
        "0,1": make_action("dev.photosweep.deck.smartkey5", "Smart Key 5 · Stage (S) / Keeper (T)", "ps.k5"),
        "1,1": make_action("dev.photosweep.deck.smartkey6", "Smart Key 6 · Undo (Z)", "ps.k6"),
        "2,1": make_action("dev.photosweep.deck.smartkey7", "Smart Key 7 · Grid ↔ Loupe (G)", "ps.k7"),
        "3,1": make_action("dev.photosweep.deck.smartkey8", "Smart Key 8 · Review & Apply", "ps.k8"),
    }

    encoder_actions = {
        "0,0": make_action("dev.photosweep.deck.smartdial1", "Smart Dial 1 · Scrub Items / Frames", "ps.d1"),
        "1,0": make_action("dev.photosweep.deck.smartdial2", "Smart Dial 2 · Cleanup Bucket", "ps.d2"),
        "2,0": make_action("dev.photosweep.deck.smartdial3", "Smart Dial 3 · Sort / Zoom / Play", "ps.d3"),
        "3,0": make_action("dev.photosweep.deck.smartdial4", "Smart Dial 4 · Threshold / Burst / Status", "ps.d4"),
    }

    main_page_manifest = {
        "Controllers": [
            {"Actions": keypad_actions, "Type": "Keypad"},
            {"Actions": encoder_actions, "Type": "Encoder"},
        ],
        "Icon": "",
        "Name": "",
    }
    default_page_manifest = {
        "Controllers": [
            {"Actions": {}, "Type": "Keypad"},
            {"Actions": {}, "Type": "Encoder"},
        ],
        "Icon": "",
        "Name": "",
    }

    prefix = f"{root_uuid}.sdProfile"
    with zipfile.ZipFile(out_path, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr(f"{prefix}/", b"")
        z.writestr(f"{prefix}/manifest.json", json.dumps(root_manifest, separators=(",", ":")))
        z.writestr(f"{prefix}/Profiles/", b"")
        z.writestr(f"{prefix}/Profiles/{main_dir}/", b"")
        z.writestr(f"{prefix}/Profiles/{main_dir}/Images/", b"")
        z.writestr(f"{prefix}/Profiles/{main_dir}/manifest.json", json.dumps(main_page_manifest, separators=(",", ":")))
        z.writestr(f"{prefix}/Profiles/{default_dir}/", b"")
        z.writestr(f"{prefix}/Profiles/{default_dir}/Images/", b"")
        z.writestr(f"{prefix}/Profiles/{default_dir}/manifest.json", json.dumps(default_page_manifest, separators=(",", ":")))

    print(f"Built {out_path} (main={main_dir}, default={default_dir})")


if __name__ == "__main__":
    main()
