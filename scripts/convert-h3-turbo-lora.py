#!/usr/bin/env python3
"""Repack a diffusers-style MiniMax-H3 Turbo LoRA (LightX2V) into the layout
stable-diffusion.cpp loads.

The engine looks tensors up by the *model's* name plus a `.lora_down`/`.lora_up`
suffix, and its H3 trunk is fused: one `attn.qkv_proj` instead of `to_q/to_k/to_v`,
one `mlp.fc1` for gate+up. sd.cpp already concatenates several LoRA parts for one
tensor when they carry `.1`, `.2`, ... between the name and the suffix, so the
fused pairs are expressed as parts and no tensor is ever recomputed:

    transformer_blocks.3.attn.to_q  -> lora.blocks.3.attn.qkv_proj.weight.lora_down
    transformer_blocks.3.attn.to_k  -> lora.blocks.3.attn.qkv_proj.weight.1.lora_down
    transformer_blocks.3.attn.to_v  -> lora.blocks.3.attn.qkv_proj.weight.2.lora_down

Only keys are rewritten, the bf16 payloads are copied byte for byte.

    python3 scripts/convert-h3-turbo-lora.py SOURCE.safetensors OUT.safetensors
"""

import json
import struct
import sys

# module inside a block -> (fused tensor, part index)
MODULES = [
    ("attn.to_q.", "attn.qkv_proj.weight", 0),
    ("attn.to_k.", "attn.qkv_proj.weight", 1),
    ("attn.to_v.", "attn.qkv_proj.weight", 2),
    ("attn.to_out.0.", "attn.out_proj.weight", 0),
    ("ff.net.0.proj.", "mlp.fc1.weight", 0),
    ("ff.net.2.", "mlp.fc2.weight", 0),
]

SUFFIXES = {
    "lora_A.default.weight": "lora_down",
    "lora_B.default.weight": "lora_up",
    # some releases store the scale per tensor instead of in the metadata
    "alpha": "alpha",
}


def rename(key):
    """diffusers key -> (engine base key, kind) or None when it has no counterpart."""
    block_prefix = None
    rest = None
    for src, dst in (("transformer_blocks.", "blocks."),
                     ("token_refiner.refiner_blocks.", "token_refiner.blocks.")):
        if key.startswith(src):
            block_prefix, rest = dst, key[len(src):]
            break
    if block_prefix is None:
        return None
    index, _, rest = rest.partition(".")
    for module, tensor, part in MODULES:
        if not rest.startswith(module):
            continue
        suffix = rest[len(module):]
        if suffix not in SUFFIXES:
            return None
        name = f"{block_prefix}{index}.{tensor}"
        if part:
            name += f".{part}"
        return f"lora.{name}", SUFFIXES[suffix]
    return None


def scalar(dtype, payload):
    """The alpha may be stored as f32, f16 or bf16 depending on the release."""
    if dtype == "F32":
        return struct.unpack("<f", payload[:4])[0]
    if dtype == "F16":
        return struct.unpack("<e", payload[:2])[0]
    if dtype == "BF16":
        return struct.unpack("<f", b"\x00\x00" + payload[:2])[0]
    raise SystemExit(f"unsupported alpha dtype {dtype}")


def read(path):
    with open(path, "rb") as f:
        header_len = struct.unpack("<Q", f.read(8))[0]
        header = json.loads(f.read(header_len))
        data = f.read()
    meta = header.pop("__metadata__", {})
    tensors = {}
    for name, info in header.items():
        begin, end = info["data_offsets"]
        tensors[name] = (info["dtype"], info["shape"], data[begin:end])
    return meta, tensors


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    meta, tensors = read(sys.argv[1])
    alpha = float(meta.get("alpha", 0) or 0)

    out = {}          # name -> (dtype, shape, payload)
    ranks = {}        # base key -> rank
    alphas = {}       # base key -> alpha, when the release stores it per tensor
    skipped = 0
    for name in sorted(tensors):
        renamed = rename(name)
        if renamed is None:
            skipped += 1
            continue
        base, kind = renamed
        dtype, shape, payload = tensors[name]
        if kind == "alpha":
            alphas[base] = scalar(dtype, payload)
            continue
        out[f"{base}.{kind}"] = (dtype, shape, payload)
        if kind == "lora_down":
            ranks[base] = shape[0]

    for base, rank in ranks.items():
        value = alphas.get(base, alpha)
        if not value:
            continue
        # scalar f32 alpha, so the engine's scale is alpha/rank as trained
        out[f"{base}.alpha"] = ("F32", [], struct.pack("<f", value))

    header = {"__metadata__": {"format": "pt", "converted_from": sys.argv[1].split("/")[-1]}}
    blob = bytearray()
    for name in sorted(out):
        dtype, shape, payload = out[name]
        begin = len(blob)
        blob += payload
        while len(blob) % 8:
            blob.append(0)
        header[name] = {"dtype": dtype, "shape": shape, "data_offsets": [begin, begin + len(payload)]}

    encoded = json.dumps(header, separators=(",", ":")).encode()
    with open(sys.argv[2], "wb") as f:
        f.write(struct.pack("<Q", len(encoded)))
        f.write(encoded)
        f.write(blob)

    print(f"{len(out)} tensors written, {skipped} keys had no H3 counterpart, alpha={alpha}")


if __name__ == "__main__":
    main()
