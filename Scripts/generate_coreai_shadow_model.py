#!/usr/bin/env python3
"""Export a weight-free Core AI shadow graph; never reads personal learning.

Authoring environment only (not app dependencies):
  python3 -m venv /tmp/ventilador-coreai-authoring
  /tmp/ventilador-coreai-authoring/bin/pip install coreai-torch==0.4.3 torch==2.13.0
  /tmp/ventilador-coreai-authoring/bin/python Scripts/generate_coreai_shadow_model.py --output /new/path/ThermalShadow.aimodel

Requires macOS 27 and Apple's Core AI authoring tools. The graph takes the
current 321 parameters as an input; no trained weights are embedded or saved.
"""

import argparse
import linecache
import math
import os
import sys
from pathlib import Path

# Torch and Core AI preserve source locations in the exported graph. Compile
# under a stable, neutral filename and cwd before defining any model code;
# otherwise an author's home directory can leak into the shipping asset.
if __name__ == "__main__" and not globals().get("_NEUTRAL_SOURCE_LOCATIONS", False):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    destination = parser.parse_args().output.expanduser().absolute()
    source = Path(__file__).read_text(encoding="utf-8")
    neutral_filename = "VentiladorMacOS/Scripts/generate_coreai_shadow_model.py"
    linecache.cache[neutral_filename] = (len(source), None, source.splitlines(True), neutral_filename)
    sys.argv = [neutral_filename, "--output", str(destination)]
    previous_directory = Path.cwd()
    globals()["__file__"] = neutral_filename
    globals()["_NEUTRAL_SOURCE_LOCATIONS"] = True
    try:
        os.chdir("/")
        exec(compile(source, neutral_filename, "exec"), globals())
    finally:
        os.chdir(previous_directory)
    raise SystemExit(0)

import torch
from coreai.authoring import OSVersion
from coreai.runtime import AIModelAssetMetadata
from coreai_torch import TorchConverter, get_decomp_table


class ThermalShadow(torch.nn.Module):
    @staticmethod
    def gelu(value):
        value = torch.clamp(value, -15.0, 15.0)
        argument = math.sqrt(2.0 / math.pi) * (value + 0.044715 * value * value * value)
        return 0.5 * value * (1.0 + torch.tanh(torch.clamp(argument, -15.0, 15.0)))

    def forward(self, features, parameters):
        first = self.gelu(features @ parameters[0:160].reshape(16, 10).T + parameters[160:176])
        second = self.gelu(first @ parameters[176:304].reshape(8, 16).T + parameters[304:312])
        output = second @ parameters[312:320].reshape(1, 8).T + parameters[320:321]
        return torch.clamp(output * 100.0, 30.0, 115.0)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.output.suffix != ".aimodel" or args.output.exists():
        parser.error("--output must be a new .aimodel path")
    model = ThermalShadow().eval()
    # Synthetic shapes only: both arrays remain graph inputs after export.
    features = torch.zeros((1, 10), dtype=torch.float32)
    parameters = torch.zeros((321,), dtype=torch.float32)
    exported = torch.export.export(model, (features, parameters)).run_decompositions(get_decomp_table())
    program = TorchConverter().add_exported_program(
        exported, input_names=["features", "parameters"],
        output_names=["temperatureCelsius"], entrypoint_name="predict"
    ).to_coreai()
    metadata = AIModelAssetMetadata()
    metadata.author = "Ventilador macOS"
    metadata.license = "MIT"
    metadata.model_description = "Read-only thermal MLP shadow graph; all 321 weights and biases are runtime inputs."
    metadata.set_custom("ventiladorInputContract", "features10-parameters321-float32-v1")
    program.save_asset(args.output, metadata=metadata, minimum_os=OSVersion.v27)
    print(args.output)


if __name__ == "__main__":
    main()
