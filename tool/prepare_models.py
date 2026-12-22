#!/usr/bin/env python3
"""Fetch the pinned local inference models and example WAV."""

from argparse import ArgumentParser
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from pathlib import Path
from shutil import copyfile, copyfileobj
from subprocess import run
from tarfile import open as open_tar
from tempfile import TemporaryDirectory

MODULE = Path(__file__).resolve().parents[1]
MODELS = MODULE / "models"
EXAMPLE_ASSETS = MODULE / "example" / "assets"
RELEASES = "https://github.com/k2-fsa/sherpa-onnx/releases/download"
ZIPFORMER = (
    "https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-zh-14M-2023-02-23"
    "/resolve/204ad334e2e683fd295359930cc16fc0432a23ac"
)
PYANNOTE = (
    "https://huggingface.co/csukuangfj/sherpa-onnx-pyannote-segmentation-3-0"
    "/resolve/9403a6902bb58e3d5ae8c7e77c3422de279db2e0"
)
SENSEVOICE = (
    "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"
    "/resolve/2365baeacb507f821a0c8120fcee3d484dba7a07"
)
NEMOTRON_NAME = "nemotron-3-diarization.int8.onnx"
NEMOTRON_RELEASE = "sherpa-onnx-nemotron-3-diarization-int8-2026-12-21"
X_ASR_RELEASE = "sherpa-onnx-x-asr-zipformer-transducer-zh-en-punct-int8-2026-06-03"

X_ASR_FILES = (
    ("x-asr-encoder.onnx", "encoder-epoch-99-avg-1.int8.onnx", 161_015_713,
     "7f6aa62056efd8af9da13e0faa81cd3f284d2fb2e3b63de56fd2dfd3450910dc"),
    ("x-asr-decoder.onnx", "decoder-epoch-99-avg-1.onnx", 11_309_084,
     "72f47405d3c1033bebccbef82f90071e7b4ba3e71b9c986f2b74244b25723aed"),
    ("x-asr-joiner.onnx", "joiner-epoch-99-avg-1.int8.onnx", 2_581_422,
     "aedb7fa697b2ab43f20499826fff7c997eea7d67db77be97769aeeeb726e63b3"),
    ("x-asr-tokens.txt", "tokens.txt", 58_806,
     "b818a60878b9aae978cbb8ad594acbd403d76d1af2e31ef4197c84e2dbdba27c"),
)

DOWNLOADS = [
    (
        MODELS / "segmentation.onnx",
        f"{PYANNOTE}/model.int8.onnx",
        1_540_506,
        "d582f4b4c6b48205de7e0643c57df0df5615a3c176189be3fc461e9d18827b5d",
    ),
    (
        MODELS / "pyannote.LICENSE",
        f"{PYANNOTE}/LICENSE",
        1_061,
        "14d7016ad68e7394d6e6b78d96cc2ae431c905287b89674cfdf021e79e62b8ba",
    ),
    (
        MODELS / "embedding.onnx",
        f"{RELEASES}/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh-cn_16k-common.onnx",
        28_281_139,
        "e6af4d4c444f3dab01d991bb9b7d5af98eb979e329f6c8880a19d5553561ed25",
    ),
    (
        MODELS / "encoder.onnx",
        f"{ZIPFORMER}/encoder-epoch-99-avg-1.int8.onnx",
        21_621_684,
        "1c556ea57cec304e55ec4b72e52c1cc098bb01476ed7d90f3de939fe126487b1",
    ),
    (
        MODELS / "decoder.onnx",
        f"{ZIPFORMER}/decoder-epoch-99-avg-1.int8.onnx",
        1_888_682,
        "22f123bb8cba9b38974b3df18a3f45e7081f4985ebb2e075d9f21f618c468bbf",
    ),
    (
        MODELS / "joiner.onnx",
        f"{ZIPFORMER}/joiner-epoch-99-avg-1.int8.onnx",
        1_795_562,
        "a7cf9d82757bdcf786059454495a9ca95e4bd7347f72473fc08d794475c36169",
    ),
    (
        MODELS / "tokens.txt",
        f"{ZIPFORMER}/tokens.txt",
        48_697,
        "8b294db9045d6e5f94647f4c1eec1af4da143a75053c399611444b378ff966ac",
    ),
    (
        EXAMPLE_ASSETS / "sample.wav",
        f"{RELEASES}/speaker-segmentation-models/0-four-speakers-zh.wav",
        1_819_586,
        "bedf036caed208386c67b4ef4b11f83d74dd0d420b102163a1c33cd09cde7010",
    ),
]

ENHANCED_DOWNLOADS = [
    (
        MODELS / "sensevoice.onnx",
        f"{SENSEVOICE}/model.int8.onnx",
        239_233_841,
        "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51",
    ),
    (
        MODELS / "sensevoice-tokens.txt",
        f"{SENSEVOICE}/tokens.txt",
        315_894,
        "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc",
    ),
    (
        MODELS / "sensevoice.LICENSE",
        f"{SENSEVOICE}/LICENSE",
        71,
        "221c6df10b0931a5629adad671ea48fb7747e034c414b6d2bfa275bc3dd4ea17",
    ),
]


def verified(path, size, checksum):
    if not path.is_file() or path.stat().st_size != size:
        return False
    with path.open("rb") as source:
        digest = sha256()
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest() == checksum


def download(url, destination):
    run(
        ["curl", "--fail", "--silent", "--show-error", "--location",
         "--retry", "2", "--max-time", "120", "--output", str(destination), url],
        check=True,
    )


def copy_verified(source, destination, size, checksum):
    if not verified(destination, size, checksum):
        destination.parent.mkdir(parents=True, exist_ok=True)
        partial = destination.with_suffix(destination.suffix + ".part")
        try:
            copyfile(source, partial)
            partial.replace(destination)
        finally:
            partial.unlink(missing_ok=True)


def bundle_model(destination, size, checksum):
    if EXAMPLE_ASSETS is None:
        return
    bundled = EXAMPLE_ASSETS / "models" / destination.name
    copy_verified(destination, bundled, size, checksum)


def fetch(entry):
    destination, url, size, checksum = entry
    if not verified(destination, size, checksum):
        destination.parent.mkdir(parents=True, exist_ok=True)
        partial = destination.with_suffix(destination.suffix + ".part")
        try:
            download(url, partial)
            if not verified(partial, size, checksum):
                raise ValueError(f"Download failed validation: {destination.name}")
            partial.replace(destination)
        finally:
            partial.unlink(missing_ok=True)

    if destination.parent == MODELS:
        bundle_model(destination, size, checksum)

    print(f"Ready: {destination.relative_to(MODULE)}")


def prepare_archive_models(category, release, archive_size, archive_checksum, files):
    missing = [
        (name, original, size, checksum)
        for name, original, size, checksum in files
        if not verified(MODELS / name, size, checksum)
    ]
    if missing:
        archive_name = f"{release}.tar.bz2"
        with TemporaryDirectory(prefix="offline-asr-models-", dir=MODELS.parent) as temporary:
            archive = Path(temporary) / archive_name
            download(f"{RELEASES}/{category}/{archive_name}", archive)
            if not verified(archive, archive_size, archive_checksum):
                raise ValueError(f"Download failed validation: {archive_name}")
            pending = {
                f"{release}/{original}": (name, size, checksum)
                for name, original, size, checksum in missing
            }
            with open_tar(archive, "r|bz2") as bundle:
                for member in bundle:
                    entry = pending.pop(member.name, None)
                    if entry is None:
                        continue
                    name, size, checksum = entry
                    if not member.isfile() or member.size != size:
                        raise ValueError(f"Unexpected archive member: {member.name}")
                    extracted = Path(temporary) / name
                    with bundle.extractfile(member) as source, extracted.open("wb") as output:
                        copyfileobj(source, output, length=1024 * 1024)
                    if not verified(extracted, size, checksum):
                        raise ValueError(f"Extracted model failed validation: {name}")
                    copy_verified(extracted, MODELS / name, size, checksum)
                    if not pending:
                        break
            if pending:
                raise ValueError(f"Missing archive members: {', '.join(pending)}")
    for name, _, size, checksum in files:
        bundle_model(MODELS / name, size, checksum)
        print(f"Ready: {MODELS / name}")


def bundle_notices(prefix):
    notices = MODULE / "tool" / "model_notices"
    for suffix in ("LICENSE", "NOTICE"):
        name = f"{prefix}.{suffix}"
        source = notices / name
        content = source.read_bytes()
        size, checksum = len(content), sha256(content).hexdigest()
        destination = MODELS / name
        copy_verified(source, destination, size, checksum)
        bundle_model(destination, size, checksum)


def prepare_nemotron():
    prepare_archive_models(
        "speaker-segmentation-models", NEMOTRON_RELEASE, 67_813_246,
        "cbc655c4bead88b20d4b229b84db6084631a1699170d3c8c5ea38bfa3e5ccf53",
        ((NEMOTRON_NAME, NEMOTRON_NAME, 104_148_546,
          "f8080df07a3d4f9410cca87d2af09f07d0d71eb293665a7913ae13a262af3040"),),
    )
    bundle_notices("nemotron-3-diarization")


def prepare_x_asr():
    prepare_archive_models(
        "asr-models", X_ASR_RELEASE, 136_396_739,
        "5d02c36d7b44e886b7c8f0d8e051f8713acab96c264bb6ef9e718be39a6a2224",
        X_ASR_FILES,
    )
    bundle_notices("x-asr")


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument(
        "--enhanced",
        action="store_true",
        help="Also prepare the optional SenseVoiceSmall INT8 model (~239 MB).",
    )
    parser.add_argument(
        "--nemotron",
        action="store_true",
        help="Also prepare the optional Nemotron 3 diarization INT8 model (~104 MB).",
    )
    parser.add_argument(
        "--x-asr",
        action="store_true",
        help="Also prepare the native X-ASR INT8 transducer (~175 MB).",
    )
    parser.add_argument(
        "--mobile-assets", type=Path,
        help="Prepare only Nemotron and X-ASR in a host app's asset directory.",
    )
    args = parser.parse_args()
    if args.mobile_assets:
        MODELS = args.mobile_assets.resolve()
        MODELS.mkdir(parents=True, exist_ok=True)
        EXAMPLE_ASSETS = None
        prepare_nemotron()
        prepare_x_asr()
        raise SystemExit(0)
    downloads = DOWNLOADS + ENHANCED_DOWNLOADS if args.enhanced else DOWNLOADS
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(fetch, downloads))
    if args.nemotron:
        prepare_nemotron()
    if args.x_asr:
        prepare_x_asr()
