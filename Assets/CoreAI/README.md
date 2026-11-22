# Core AI shadow graph

`ThermalShadow.aimodel` implements the same 10→16→8→1 MLP and clipped tanh-GELU used by `ThermalNeuralNetwork`. Its inputs are `features` (`Float32[1,10]`) and `parameters` (`Float32[321]`); its output is `temperatureCelsius` (`Float32[1,1]`). The asset contains no trained parameters or personal learning data. Current weights and biases are supplied only in memory when the person requests a benchmark.

The input contract is `features10-parameters321-float32-v1`. Parameter order is each layer's row-major weights followed by its biases: 160+16, 128+8, 8+1. The graph clamps GELU values and arguments to −15…15 and the final Celsius output to 30…115, matching the production code.

Regenerate a new asset using `Scripts/generate_coreai_shadow_model.py`, Apple `coreai-torch` 0.4.3 and PyTorch 2.13.0 in a separate authoring environment. The generator recompiles its source with a neutral filename and working directory before export, so preserved debug locations contain no author's home or workspace path. It serializes using the public `OSVersion.v27` format. The authoring tools do not stamp a minimum platform target spec; runtime specialization uses the host version, and this asset has been exercised on macOS 27.3. These Python packages are not application dependencies. The build copies the asset to `Contents/Resources/CoreAI/ThermalShadow.aimodel`.

The service first checks input validity, asset metadata, function inputs/outputs and numerical parity over sixteen synthetic contexts. It reports the available compute units, wall-clock inference latency, process CPU time and a fingerprint of the supplied network. Available units or specialization preferences do not prove which unit executed the graph. Energy is not measured. The service never replaces or trains the production network.

A real macOS 27.3 comparison using the current Swift layer implementations and a deterministic, varying-output network passed parity with a maximum error below 0.000006 °C. In that isolated run Accelerate was substantially faster for this small network; the benchmark remains an optional comparison in shadow, not an automatic backend migration.
