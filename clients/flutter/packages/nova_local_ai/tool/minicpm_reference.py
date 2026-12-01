"""Dumps what mlx-vlm computes for MiniCPM-V, for `MiniCPMVParityTests` to compare the Swift port against.

    python -I minicpm_reference.py <model directory> <picture> <output directory>

Needs mlx-vlm 0.8.1. Writes reference.safetensors and reference.json.
"""

import json
import sys

import mlx.core as mx
import numpy as np
from mlx.utils import tree_map
from mlx_vlm import load
from mlx_vlm.generate import generate
from PIL import Image

MAX_SLICES = 4
PATCH = 14

model_path, picture, out = sys.argv[1:4]
model, processor = load(model_path)
processor.image_processor.max_slice_nums = MAX_SLICES

question = "用一句话说说图里有什么。"
messages = [{"role": "user", "content": [{"type": "image"}, {"type": "text", "text": question}]}]
prompt = processor.apply_chat_template(messages, tokenize=False, add_generation_prompt=True, enable_thinking=False)
image = Image.open(picture).convert("RGB")
inputs = processor(text=[prompt], images=[[image]])

ids = np.asarray(inputs["input_ids"])
grids = [[int(v) for v in grid] for grid in np.asarray(inputs["tgt_sizes"][0])]
patches = []
for packed, (rows, columns) in zip(inputs["pixel_values"][0], grids):
    # (channels, 14, patches * 14) to (patches, 14, 14, channels), patches in raster order.
    packed = np.asarray(packed)
    patches.append(packed.reshape(3, PATCH, rows * columns, PATCH).transpose(2, 1, 3, 0))
patches = np.concatenate(patches)

features = model.get_vision_embedding(inputs["pixel_values"], inputs["tgt_sizes"])[0]
embeddings = model.get_input_embeddings(
    mx.array(ids), inputs["pixel_values"], tgt_sizes=inputs["tgt_sizes"], mask=None)
positions = embeddings.position_ids
logits = model.language_model(
    mx.array(ids), inputs_embeds=embeddings.inputs_embeds, position_ids=positions,
    rope_deltas=embeddings.rope_deltas).logits[0, -1]

arrays = {
    "ids": mx.array(ids[0].astype(np.int32)),
    "patches": mx.array(patches.astype(np.float32)),
    "features": features.astype(mx.float32),
    "positions": positions[:, 0].astype(mx.int32),
    "logits": logits.astype(mx.float32),
}
answer = generate(model, processor, prompt, image=[picture], temperature=0.0, max_tokens=40, verbose=False,
                  max_slice_nums=MAX_SLICES)
# The vision network once more in float32: bfloat16 alone moves the features by a few percent.
for part in (model.vision_tower, model.vit_merger, model.merger):
    part.update(tree_map(lambda a: a.astype(mx.float32), part.parameters()))
arrays["features32"] = model.get_vision_embedding(inputs["pixel_values"], inputs["tgt_sizes"])[0].astype(mx.float32)
mx.save_safetensors(f"{out}/reference.safetensors", arrays)
json.dump({"question": question, "picture": picture, "grids": grids, "answer": getattr(answer, "text", answer)},
          open(f"{out}/reference.json", "w"), ensure_ascii=False, indent=1)
print(open(f"{out}/reference.json").read())
print("tokens", ids.shape, "features", features.shape, "patches", patches.shape)
