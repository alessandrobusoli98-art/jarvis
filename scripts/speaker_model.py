"""Prepara il modello locale per riconoscere la voce dell'utente (impronta vocale).

Scarica una volta il modello ECAPA-TDNN di SpeechBrain (speechbrain/spkrec-ecapa-voxceleb, Apache-2.0),
lo converte in Core ML con l'estrazione delle feature inclusa (audio 16 kHz mono -> impronta a 192 valori)
e lo compila in ~/.jarvis/voce/ecapa.mlmodelc. Da lì in poi tutto gira sul Mac: nessuna registrazione
lascia il computer.

Uso (una volta sola):
    uv venv -p 3.12 ~/.cache/jarvis-speaker/.venv
    uv pip install -p ~/.cache/jarvis-speaker/.venv/bin/python "torch==2.7.0" "torchaudio==2.7.0" coremltools speechbrain numpy
    ~/.cache/jarvis-speaker/.venv/bin/python scripts/speaker_model.py

Opzione --check FILE.wav ...: confronta l'uscita Core ML con SpeechBrain originale sugli stessi file.
"""
import math
import os
import subprocess
import sys
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

OUT = Path.home() / ".jarvis" / "voce"
SR = 16000
N_FFT = 400
HOP = 160


class Featurizer(torch.nn.Module):
    """Fbank a 80 bande identico a speechbrain.lobes.features.Fbank + normalizzazione per frase,
    ma con la STFT scritta come convoluzione (Core ML non converte torch.stft)."""

    def __init__(self, fbank_module):
        super().__init__()
        win = torch.hamming_window(N_FFT)
        n = torch.arange(N_FFT, dtype=torch.float64)
        k = torch.arange(N_FFT // 2 + 1, dtype=torch.float64)
        ang = 2 * math.pi * k[:, None] * n[None, :] / N_FFT
        self.register_buffer("cos_k", (torch.cos(ang) * win.double()).float().unsqueeze(1))
        self.register_buffer("sin_k", (-torch.sin(ang) * win.double()).float().unsqueeze(1))
        fb = fbank_module.compute_fbanks
        f_c = fb.f_central.repeat(fb.all_freqs_mat.shape[1], 1).transpose(0, 1)
        band = fb.band.repeat(fb.all_freqs_mat.shape[1], 1).transpose(0, 1)
        self.register_buffer("fbank_matrix", fb._create_fbank_matrix(f_c, band).detach().clone())
        self.multiplier = fb.multiplier
        self.amin = fb.amin
        self.ref_value = fb.ref_value
        self.db_multiplier = fb.db_multiplier
        self.top_db = fb.top_db

    def forward(self, wav):  # wav: [1, N]
        x = F.pad(wav.unsqueeze(1), (N_FFT // 2, N_FFT // 2))  # center=True, pad "constant"
        re = F.conv1d(x, self.cos_k, stride=HOP)
        im = F.conv1d(x, self.sin_k, stride=HOP)
        power = re * re + im * im  # [1, 201, T]  (spectral_magnitude con power=1 -> |X|^2)
        mel = torch.matmul(power.transpose(1, 2), self.fbank_matrix)  # [1, T, 80]
        x_db = self.multiplier * torch.log10(torch.clamp(mel, min=self.amin))
        x_db = x_db - self.multiplier * self.db_multiplier
        new_min = torch.amax(x_db) - self.top_db
        x_db = torch.maximum(x_db, new_min)
        return x_db - x_db.mean(dim=1, keepdim=True)  # InputNormalization "sentence", senza varianza


class Embedder(torch.nn.Module):
    def __init__(self, classifier):
        super().__init__()
        self.feat = Featurizer(classifier.mods.compute_features)
        self.ecapa = classifier.mods.embedding_model

    def forward(self, audio):
        e = self.ecapa(self.feat(audio)).reshape(1, -1)
        return e / torch.linalg.vector_norm(e, dim=1, keepdim=True)


def load_classifier():
    from speechbrain.inference.speaker import EncoderClassifier
    return EncoderClassifier.from_hparams(
        source="speechbrain/spkrec-ecapa-voxceleb",
        savedir=str(Path.home() / ".cache" / "jarvis-speaker" / "spkrec-ecapa-voxceleb"),
        run_opts={"device": "cpu"},
    ).eval()


def read_wav(path):
    import soundfile as sf
    import torchaudio
    data, sr = sf.read(path, dtype="float32", always_2d=True)
    w = torch.from_numpy(data.mean(axis=1)).unsqueeze(0)
    if sr != SR:
        w = torchaudio.functional.resample(w, sr, SR)
    return w


def main():
    torch.set_grad_enabled(False)
    clf = load_classifier()
    model = Embedder(clf).eval()

    check_files = sys.argv[sys.argv.index("--check") + 1:] if "--check" in sys.argv else []

    # Le feature riscritte devono coincidere con quelle di SpeechBrain.
    w = torch.randn(1, SR * 3) * 0.1
    ref = clf.mods.mean_var_norm(clf.mods.compute_features(w), torch.ones(1))
    mine = model.feat(w)
    print("scarto feature (max):", float((ref - mine).abs().max()))

    import coremltools as ct
    traced = torch.jit.trace(model, torch.randn(1, SR * 2) * 0.1)
    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="audio", shape=(1, ct.RangeDim(lower_bound=SR // 2, upper_bound=SR * 30, default=SR * 3)))],
        outputs=[ct.TensorType(name="embedding")],
        minimum_deployment_target=ct.target.macOS14,
        compute_precision=ct.precision.FLOAT32,
        convert_to="mlprogram",
    )
    mlmodel.short_description = "Impronta vocale (ECAPA-TDNN, SpeechBrain spkrec-ecapa-voxceleb, Apache-2.0). Audio 16 kHz mono."
    OUT.mkdir(parents=True, exist_ok=True)
    pkg = OUT / "ecapa.mlpackage"
    if pkg.exists():
        subprocess.run(["rm", "-rf", str(pkg)], check=True)
    mlmodel.save(str(pkg))
    subprocess.run(["rm", "-rf", str(OUT / "ecapa.mlmodelc")], check=True)
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(pkg), str(OUT)], check=True, capture_output=True)
    subprocess.run(["rm", "-rf", str(pkg)], check=True)
    print("modello pronto:", OUT / "ecapa.mlmodelc")

    # Confronto con SpeechBrain originale (rumore + eventuali file passati con --check).
    compiled = ct.models.CompiledMLModel(str(OUT / "ecapa.mlmodelc"))
    samples = [("rumore", torch.randn(1, SR * 3) * 0.1)] + [(f, read_wav(f)) for f in check_files]
    embs = []
    for name, wav in samples:
        sb = clf.encode_batch(wav).reshape(1, -1)
        sb = sb / sb.norm()
        cm = torch.from_numpy(np.array(compiled.predict({"audio": wav.numpy().astype(np.float32)})["embedding"])).reshape(1, -1)
        print(f"{os.path.basename(name)}: coseno CoreML/SpeechBrain = {float((sb * cm).sum()):.4f}")
        embs.append((name, cm))
    for i in range(1, len(embs)):
        for j in range(i + 1, len(embs)):
            print(f"  {os.path.basename(embs[i][0])} vs {os.path.basename(embs[j][0])}: {float((embs[i][1] * embs[j][1]).sum()):.3f}")


if __name__ == "__main__":
    main()
