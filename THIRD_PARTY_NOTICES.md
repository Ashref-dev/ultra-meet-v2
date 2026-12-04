# Third-party notices

Ultra Transcribe is MIT licensed (see `LICENSE`). It includes or downloads the following work by others.

## Bundled

- **uv** (Astral), copied into the app to install the local speech runtime. MIT or Apache-2.0. https://github.com/astral-sh/uv

- **Speaker embedding model**: WeSpeaker ResNet34-LM trained on VoxCeleb, converted to Core ML by the Cicada project (`Sources/Resources/SpeakerEmbedding.mlpackage`). CC BY 4.0. https://github.com/wenet-e2e/wespeaker
- **Cicada** (wquguru), Apache-2.0: the voiceprint code in `Sources/Voices/` (filterbank, model loading, matching thresholds) and the call-end decision in `Sources/Services/CallWatcher.swift` are adapted from it, as are the export file naming rules. https://github.com/wquguru/cicada
- **Yogurt** (Frigade), MIT: Slack huddle naming follows its call-app naming rules; no code is copied. https://github.com/FrigadeHQ/yogurt

Apache License 2.0: http://www.apache.org/licenses/LICENSE-2.0. Files adapted from Cicada say so in their header.

## Downloaded on request

Speech models are downloaded from Hugging Face only when you choose them in Settings, under their own licenses: Qwen3-ASR (Apache-2.0), Whisper Large v3 Turbo (MIT), Cohere Transcribe, Parakeet TDT v3 (CC BY 4.0), Granite Speech 4.0 (Apache-2.0), Voxtral Mini Realtime (Apache-2.0). The Python runtime installs mlx, mlx-audio and their dependencies from PyPI under their own licenses.
