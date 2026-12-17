#!/usr/bin/env python3
"""Import public model metadata into Fritz's catalog without changing verified models."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import datetime
import hashlib
import io
from html import unescape
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
from urllib.error import HTTPError
from urllib.parse import quote
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
CATALOG = Path("Sources/Fritz/ModelCatalog.json")
RELEASE_FIELDS = ("release_date", "release_date_source_url", "release_date_basis")
WEIGHT_FIELDS = ("weights_url", "weight_variants")
OLLAMA_REVIEWED_FIELDS = (*RELEASE_FIELDS, *WEIGHT_FIELDS, "short_name", "variants", "variants_source_url",
                          "reasoning_options")
PROVIDERS = {"openai": "openai", "anthropic": "anthropic", "gemini": "google", "openrouter": "openrouter"}
OLLAMA_SITE = "https://ollama.com"
OLLAMA_REGISTRY = "https://registry.ollama.ai/v2/library"
GGUF_HEADER_LIMIT = 32 << 20
GGUF_NUMERIC_TYPES = ("B", "b", "H", "h", "I", "i", "f", "?", None, None, "Q", "q", "d")
OLLAMA_LOCAL = f"{OLLAMA_SITE}/search?c=local"
OLLAMA_VARIANT_FIELDS = re.compile(r'<p\s+class="col-span-2 text-neutral-500">(.*?)</p>', re.S)
OLLAMA_SIZE = re.compile(r"([0-9]+(?:\.[0-9]+)?)\s*([KMGT]B)")
OLLAMA_FAMILIES = {
    "BGE": r"bge",
    "Bonsai": r"bonsai",
    "Clef": r"clef",
    "CodeGeeX": r"codegeex",
    "Cogito": r"cogito",
    "Command": r"command",
    "D1": r"d1",
    "DeepSeek": r"deepseek|r1-1776",
    "Dolphin": r"dolphin|tinydolphin|megadolphin",
    "EXAONE": r"exaone",
    "Falcon": r"falcon",
    "Gemma": r"gemma|codegemma|embeddinggemma|functiongemma|medgemma|shieldgemma|translategemma",
    "GLM": r"glm",
    "GPT-OSS": r"gpt-oss",
    "Granite": r"granite",
    "Hermes": r"hermes|openhermes|nous-hermes",
    "Inkling": r"inkling",
    "Laguna": r"laguna",
    "LFM": r"lfm",
    "Llama": r"llama|codellama|medllama|tinyllama|yarn-llama",
    "LLaVA": r"llava|bakllava",
    "MiniCPM": r"minicpm",
    "MiMo": r"mimo",
    "Mistral": r"mistral|ministral|mixtral|magistral|mathstral|devstral|codestral|yarn-mistral",
    "Nemotron": r"nemotron",
    "Nimble": r"nimble",
    "Nomic Embed": r"nomic-embed",
    "OLMo": r"olmo",
    "Orca": r"orca|open-orca",
    "Ornith": r"ornith",
    "Perplexity Decider": r"pplx-decider",
    "Phi": r"phi",
    "Qwen": r"qwen|codeqwen|qwq",
    "SmolLM": r"smollm",
    "Snowflake Arctic Embed": r"snowflake-arctic-embed",
    "Solar": r"solar",
    "Stable LM": r"stablelm|stable-code",
    "StarCoder": r"starcoder",
    "WizardLM": r"wizardlm|wizardcoder|wizard-math|wizard-vicuna",
    "Yi": r"yi",
}
OLLAMA_NAME_PARTS = {
    "a": "A", "autotrust": "AutoTrust", "bakllava": "BakLLaVA", "bge": "BGE",
    "codegeex": "CodeGeeX",
    "codegemma": "CodeGemma", "codellama": "Code Llama", "codeqwen": "CodeQwen",
    "d1": "D1", "d3": "D3", "deepseek": "DeepSeek", "embeddinggemma": "EmbeddingGemma",
    "exaone": "EXAONE", "functiongemma": "FunctionGemma", "glm": "GLM", "jev": "Jev",
    "internlm2": "InternLM 2", "lfm2": "LFM2", "lfm2.5": "LFM2.5", "lfm3": "LFM3",
    "llava": "LLaVA", "lm": "LM", "medgemma": "MedGemma",
    "minicpm": "MiniCPM", "mimo": "MiMo", "moe": "MoE", "ocr": "OCR", "olmo": "OLMo",
    "openhermes": "OpenHermes", "pplx": "PPLX", "qwq": "QwQ", "r1": "R1",
    "rnj": "Rnj",
    "shieldgemma": "ShieldGemma", "smollm": "SmolLM", "sqlcoder": "SQLCoder",
    "stablelm": "Stable LM", "starcoder": "StarCoder", "tev1": "TEV1",
    "translategemma": "TranslateGemma", "ud": "UD", "vl": "VL", "xs": "XS",
}
VERSIONED_OLLAMA_NAME = re.compile(
    r"(codegeex|codegemma|codellama|dolphin|embeddinggemma|exaone|gemma|granite|hermes|"
    r"llama|medgemma|nemotron|olmo|orca|phi|qwen|shieldgemma|small|smollm|stablelm|starcoder|"
    r"wizardlm)(?=\d)"
)


def ollama_name(model_id):
    if model_id == "gpt-oss" or model_id.startswith("gpt-oss-"):
        return "GPT-OSS" + model_id.removeprefix("gpt-oss").replace("-", " ").title()
    parts = VERSIONED_OLLAMA_NAME.sub(r"\1-", model_id).split("-")
    return " ".join(OLLAMA_NAME_PARTS.get(part, part.capitalize()) for part in parts)


def ollama_variant(listing):
    model_id = listing["id"]
    with urllib.request.urlopen(f"{OLLAMA_SITE}/library/{model_id}", timeout=30) as response:
        html = response.read().decode()
    rows = re.findall(
        rf'<a href="/library/{re.escape(model_id)}:([^"]+)"\s+class="block group-hover:underline[^"]*">'
        r'.*?</a>(.*?)</div>', html, re.S,
    )
    # Prefer the local :latest entry. Some model families only publish specific tags.
    for tag, row in sorted(rows, key=lambda row: row[0] != "latest"):
        fields = [" ".join(unescape(value).split()) for value in OLLAMA_VARIANT_FIELDS.findall(row)]
        if len(fields) != 3:
            raise ValueError(f"Ollama library displayed unexpected fields for {model_id}:{tag}")
        size, context, inputs = fields
        sizes = OLLAMA_SIZE.findall(size)
        if not sizes:
            continue
        variant = {"tag": unescape(tag), "download_sizes": [f"{amount} {unit}" for amount, unit in sizes]}
        if re.fullmatch(r"\d+(?:\.\d+)?[KM]?", context):
            variant["context_window"] = context
        if inputs:
            variant["inputs"] = [value.strip() for value in inputs.split(",")]
        return variant
    raise ValueError(f"Ollama library did not show a downloadable variant of {model_id} in its model table")


def ollama_local():
    models = {}
    for page in range(1, 101):
        request = urllib.request.Request(
            f"{OLLAMA_LOCAL}&page={page}", headers={"HX-Request": "true"}
        )
        with urllib.request.urlopen(request, timeout=30) as response:
            html = response.read().decode()
        cards = re.findall(r'<a href="/library/([a-z0-9._-]+)"([^>]*>.*?)</a>', html, re.S)
        if not cards:
            raise ValueError(f"Ollama local search returned no model cards on page {page}")
        for model_id, card in cards:
            if model_id in models:
                raise ValueError(f"Ollama local search listed {model_id} twice")
            name = ollama_name(model_id)
            family = next((family for family, pattern in OLLAMA_FAMILIES.items()
                           if re.match(rf"(?:{pattern})(?:[.\d-]|$)", model_id)), name)
            summary = re.search(r'<p\b[^>]*class="[^"]*\bline-clamp-2\b[^"]*"[^>]*>(.*?)</p>', card, re.S)
            description = " ".join(unescape(re.sub(r"<[^>]+>", "", summary[1])).split()) if summary else ""
            models[model_id] = {
                "id": model_id,
                "name": name,
                "family": family,
                **({"description": description} if description else {}),
                "capabilities": re.findall(r'bg-indigo-50[^>]*>([a-z]+)</span>', card),
            }
        if f'hx-get="/search?page={page + 1}"' not in html:
            with ThreadPoolExecutor(max_workers=6) as pool:
                for model, variant in zip(models.values(), pool.map(ollama_variant, models.values())):
                    model["reference_variant"] = variant
            return {"source": OLLAMA_LOCAL, "models": list(models.values())}
    raise ValueError("Ollama local search exceeded 100 pages")


def gguf_metadata(payload):
    """Check a bounded GGUF prefix without downloading the weights."""
    header = io.BytesIO(payload)

    def number(fmt):
        return struct.unpack("<" + fmt, header.read(struct.calcsize(fmt)))[0]

    def string(keep):
        length = number("Q")
        if length > len(payload) - header.tell():
            raise ValueError("incomplete GGUF string")
        if keep:
            return header.read(length).decode()
        header.seek(length, io.SEEK_CUR)

    if header.read(4) != b"GGUF" or number("I") not in (2, 3):
        raise ValueError("unsupported GGUF header")
    tensor_count = number("Q")
    fields = {}
    for _ in range(number("Q")):
        key, field_type = string(True), number("I")
        keep = key in {"general.architecture", "general.file_type", "tokenizer.chat_template", "split.count", "general.type"} or key.endswith(
            (".context_length", ".attention.causal")
        )
        if field_type == 8:
            value = string(keep)
        elif field_type == 9:
            element, count = number("I"), number("Q")
            if element == 8:
                for _ in range(count):
                    string(False)
            else:
                header.seek(count * struct.calcsize(GGUF_NUMERIC_TYPES[element]), io.SEEK_CUR)
            value = None
        else:
            value = number(GGUF_NUMERIC_TYPES[field_type])
        if header.tell() > len(payload):
            raise ValueError("incomplete GGUF header")
        if keep:
            fields[key] = value
    # Some standalone-looking Qwen4 exports omit the required lookup table.
    # The native bridge maps large tables from disk on demand.
    if fields.get("general.architecture") == "qwen4exp" and fields.get("split.count", 1) == 1:
        table = None
        offsets = []
        for _ in range(tensor_count):
            name, dimensions = string(True), number("I")
            if not 1 <= dimensions <= 4:
                raise ValueError("invalid GGUF tensor shape")
            header.seek(8 * dimensions + 4, io.SEEK_CUR)
            offset = number("Q")
            offsets.append(offset)
            if name == "per_layer_token_embd.weight":
                table = offset
        if table is None:
            raise ValueError("missing Qwen4 lookup table")
        size = min((offset for offset in offsets if offset > table), default=table) - table
        if size > 4 << 30:
            fields["disk_backed_weight_bytes"] = size
    return fields


def ollama_native_artifact(listing):
    tag = listing["reference_variant"]["tag"]
    repository = f'{OLLAMA_REGISTRY}/{listing["id"]}'
    with urllib.request.urlopen(f"{repository}/manifests/{tag}", timeout=30) as response:
        raw = response.read(1 << 20)
    layers = json.loads(raw)["layers"]
    weights = [layer for layer in layers if layer["mediaType"] == "application/vnd.ollama.image.model"]
    if len(weights) != 1 or any(
        layer["mediaType"] in {"application/vnd.ollama.image.projector", "application/vnd.ollama.image.adapter"}
        for layer in layers
    ):
        return None
    layer = weights[0]
    digest = layer["digest"]
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        raise ValueError(f"Invalid Ollama blob digest for {listing['id']}:{tag}")
    request = urllib.request.Request(f"{repository}/blobs/{digest}", headers={"Range": f"bytes=0-{GGUF_HEADER_LIMIT-1}"})
    with urllib.request.urlopen(request, timeout=30) as response:
        payload = response.read(GGUF_HEADER_LIMIT)
    try:
        fields = gguf_metadata(payload)
    except (ValueError, struct.error, IndexError, KeyError, OverflowError, TypeError) as error:
        print(f'{listing["id"]}:{tag}: {error}', file=sys.stderr)
        return None
    return hashlib.sha256(raw).hexdigest(), layer, fields


def chat_format(fields, architectures, quantizations):
    architecture = fields.get("general.architecture")
    context = fields.get(f"{architecture}.context_length")
    quantization = quantizations.get(fields.get("general.file_type"))
    # Fritz's chat harness needs a causal decoder and a built-in Jinja template.
    if (fields.get("split.count", 1) != 1 or fields.get("general.type", "model") != "model"
            or architecture == "dflash" or architecture not in architectures
            or fields.get(f"{architecture}.attention.causal") is False
            or not fields.get("tokenizer.chat_template") or not isinstance(context, int)
            or not 1 <= context <= 2**31 - 1 or quantization is None):
        raise ValueError("unsupported, split or non-chat GGUF")
    return architecture, context


def chat_capabilities(fields, name):
    """Template features are hints. Only a matching inference probe verifies behavior."""
    template = fields["tokenizer.chat_template"]
    # Keep in sync with fl_has_tool_template in native/bridge.cpp.
    native = "tools" in template and "tool_call.id|length != 9" not in template
    tags = ["Native tools" if native else "Emulated tools"]
    if "enable_thinking" in template or "reasoning_effort" in template or "<think>" in template:
        tags.append("Reasoning")
    if re.search(r"code[r]?|coding", name, re.I):
        tags.append("Coding")
    return tags


def apply_probe_results(catalog, path):
    models = {model["id"]: model for model in catalog["local_chat"]["models"]}
    changed = False
    reports = 0
    for line in path.read_text().splitlines():
        if not line.startswith("FRITZ_CAPABILITIES "):
            continue
        report = json.loads(line.split(" ", 1)[1])
        model = models[report.pop("id")]
        if model["sha256"] != report.pop("sha256"):
            raise ValueError("Probe checksum does not match this catalog revision")
        mode = report.pop("tool_mode")
        if mode not in ("native", "emulated") or f"{mode.capitalize()} tools" not in model["capabilities"]:
            raise ValueError("Probe tool mode differs from the catalog")
        allowed = {"reasoning_control", "structured_output", "tool_selection", "tool_arguments", "tool_result"}
        if not report or not report.keys() <= allowed or not all(isinstance(v, bool) for v in report.values()):
            raise ValueError("Invalid capability probe result")
        reports += 1
        if model.get("capability_tests") != report:
            model["capability_tests"] = report
            changed = True
    if not reports:
        raise ValueError("No Fritz capability reports found")
    return changed


def native_pin(listing, artifact, architectures, quantizations):
    if artifact is None:
        return None
    revision, layer, fields = artifact
    try:
        architecture, context = chat_format(fields, architectures, quantizations)
    except ValueError:
        return None
    quantization = quantizations[fields["general.file_type"]]
    name = listing["id"]
    tag = listing["reference_variant"]["tag"]
    source_url = f"{OLLAMA_SITE}/library/{name}:{tag}"
    size = layer["size"]
    # Preserve existing IDs and file paths when the reference tag changes weights.
    sha256 = layer["digest"].removeprefix("sha256:")
    model_id = f"ollama-{name}-{re.sub(r'[^a-z0-9._-]', '-', tag.lower())}-{sha256[:12]}"
    gib = 1 << 30
    return {
        "id": model_id, "name": listing["name"] if tag == "latest" else f'{listing["name"]} ({tag})',
        "family": listing["family"], "category": "llm", "repository": f"library/{name}", "revision": revision,
        "file": f"{model_id}.gguf", "size": size, "sha256": sha256,
        "architecture": architecture, "quantization": quantization, "disable_thinking": False,
        "memory_gb": max(8, (size + gib - 1) // gib + 4), "license_url": source_url,
        "limit": {"context": context, "source_url": source_url},
        "ollama_tag": tag,
        "capabilities": chat_capabilities(fields, name),
    }


HUB = "https://huggingface.co"
HF_TRENDING = f"{HUB}/api/models?filter=gguf&sort=trendingScore&direction=-1&limit=100"
HF_VARIANTS = ("Q4_K_M", "IQ4_XS", "Q4_0", "Q5_K_M", "Q6_K", "Q8_0", "IQ3_XXS", "IQ1_M", "BF16")


def hub_json(url):
    with urllib.request.urlopen(url, timeout=30) as response:
        return json.load(response)


def recent_hub_repositories():
    cutoff = datetime.date.today() - datetime.timedelta(days=14)
    return [model["id"] for model in hub_json(HF_TRENDING)
            if model.get("pipeline_tag") in ("text-generation", "image-text-to-text")
            and not model.get("private") and not model.get("gated")
            and datetime.date.fromisoformat(model["createdAt"][:10]) >= cutoff]


def hub_variant(file, variants):
    name = file["path"]
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,230}\.gguf", name, re.I):
        return None
    if re.search(r"mmproj|imatrix|adapter|[-_.]of-\d+|(?:^|[-_.])(mtp|patch|ngram|lora|draft|dspark)(?:[-_.]|$)", name, re.I):
        return None
    return next((q for q in variants if name.upper().endswith(("-" + q + ".GGUF", "." + q + ".GGUF"))), None)


def hub_pin(repository, requested, architectures, quantizations):
    if not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9._-]{0,95}/[A-Za-z0-9_-][A-Za-z0-9._-]{0,95}", repository):
        raise ValueError(f"Invalid Hugging Face repository: {repository}")
    api = f"{HUB}/api/models/{repository}"
    info = hub_json(api)
    revision = info["sha"]
    if info.get("private") or info.get("gated") or info.get("disabled") or not re.fullmatch("[a-f0-9]{40}", revision):
        raise ValueError("not a public, ungated revision")
    files = hub_json(f"{api}/tree/{revision}?expand=true")
    variants = [*HF_VARIANTS, *sorted(set(quantizations.values()).difference(HF_VARIANTS))]
    candidates = [(variants.index(q), file["path"], file) for file in files
                  if (q := hub_variant(file, variants)) and (not requested or requested == file["path"])]
    if not candidates:
        raise ValueError("no matching standalone GGUF")
    rank, name, file = min(candidates)
    lfs = file.get("lfs", {})
    size, digest = file["size"], lfs.get("oid", "")
    if not re.fullmatch("[a-f0-9]{64}", digest) or lfs.get("size") != size or not 0 < size < 2**63:
        raise ValueError("missing LFS checksum or size")
    url = f"{HUB}/{repository}"
    request = urllib.request.Request(f"{url}/resolve/{revision}/{name}", headers={"Range": f"bytes=0-{GGUF_HEADER_LIMIT-1}"})
    with urllib.request.urlopen(request, timeout=60) as response:
        fields = gguf_metadata(response.read(GGUF_HEADER_LIMIT))
    arch, context = chat_format(fields, architectures, quantizations)
    disk = fields.get("disk_backed_weight_bytes", 0)
    if disk >= size:
        raise ValueError("invalid GGUF tensor offsets")
    commit = file["lastCommit"]
    if not re.fullmatch("[a-f0-9]{40}", commit["id"]):
        raise ValueError("invalid publication commit")
    date = datetime.date.fromisoformat(commit["date"][:10])
    variant = variants[rank]
    title = re.sub(r"(?i)-gguf$", "", repository.split("/")[1]).replace("_", " ")
    return {
        "id": f"gguf-{digest[:16]}", "name": f"{title} ({variant})", "family": repository.split("/")[0],
        "category": "llm", "repository": repository, "revision": revision, "file": name, "size": size,
        "sha256": digest, "architecture": arch, "quantization": variant, "disable_thinking": False,
        **({"abliterated": True} if "abliterated" in title.lower() else {}),
        **({"disk_backed_weight_bytes": disk} if disk else {}),
        "memory_gb": max(8, (size - disk + (1 << 30) - 1) // (1 << 30) + 4),
        "license_url": f"{url}#license", "weights_url": f"{url}/blob/{revision}/{name}",
        "limit": {"context": context, "source_url": url},
        "release_date": date.isoformat(), "release_date_source_url": f'{url}/commit/{commit["id"]}',
        "release_date_basis": "weight_publication", "runtime_verified": False,
        "capabilities": chat_capabilities(fields, title),
    }


def add_hub_pins(catalog, selections):
    source = os.environ.get("FRITZ_LLAMA_SOURCE")
    if not source:
        raise SystemExit("Run the Hugging Face refresh with mise exec -- python3 scripts/update-model-catalog.py")
    formats = native_engine_formats(Path(source))
    pins = catalog["local_chat"]["models"]
    known = {pin["repository"] for pin in pins}
    digests = {pin["sha256"] for pin in pins}
    filenames = {pin["file"].casefold() for pin in pins}
    before = len(pins)
    for selection in selections or recent_hub_repositories():
        repository, _, requested = selection.partition(":")
        if not selections and repository in known:
            continue
        try:
            pin = hub_pin(repository, requested, *formats)
            if pin["sha256"] in digests:
                continue
            if pin["file"].casefold() in filenames:
                raise ValueError("filename already pinned to different weights")
        except HTTPError as error:
            if selections or error.code not in (401, 403, 404, 410):
                raise
            print(f"Skipped {selection}: HTTP {error.code}", file=sys.stderr)
            continue
        except (ValueError, struct.error, IndexError, KeyError, OverflowError, TypeError) as error:
            if selections:
                raise SystemExit(f"{selection}: {error}") from error
            print(f"Skipped {selection}: {error}", file=sys.stderr)
            continue
        pins.append(pin)
        filenames.add(pin["file"].casefold())
        digests.add(pin["sha256"])
    print(f"Added {len(pins) - before} unverified Hugging Face GGUFs")
    return len(pins) != before


def native_engine_formats(llama_source):
    formats = (llama_source / "include/llama.h").read_text()
    architectures = set(re.findall(r'{ LLM_ARCH_\w+,\s+"([^"]+)"', (llama_source / "src/llama-arch.cpp").read_text()))
    quantizations = {int(number): name for name, number in
                     re.findall(r"^\s*LLAMA_FTYPE_(?:MOSTLY_|ALL_)(\w+)\s*=\s*(\d+)", formats, re.M)}
    return architectures, quantizations


def ollama_chat_listings(listings):
    return [listing for listing in listings if not {"decision", "embedding", "audio"} & set(listing["capabilities"])
            and listing["id"] not in ("phonon", "glm-ocr", "deepseek-ocr")]


def add_native_ollama_pins(catalog, llama_source):
    architectures, quantizations = native_engine_formats(llama_source)
    listings = ollama_chat_listings(catalog["ollama_local"]["models"])
    pins = catalog["local_chat"]["models"]
    digests = {pin["sha256"] for pin in pins}
    before = len(pins)
    with ThreadPoolExecutor(max_workers=8) as pool:
        for listing, artifact in zip(listings, pool.map(ollama_native_artifact, listings), strict=True):
            pin = native_pin(listing, artifact, architectures, quantizations)
            if pin is not None and pin["sha256"] not in digests:
                pins.append(pin)
                digests.add(pin["sha256"])
    print(f"Added {len(pins) - before} compatible Ollama chat artifacts")
    return len(pins) != before


def cache_reference_tokens(model):
    limit = model["limit"]
    if model["category"] != "llm":
        return limit.get("context") or limit["input"]
    # Preserve measured samples. New pins use a modest reference window for
    # comparing RAM estimates, independent of the runtime's memory budget.
    reference = model.get("kv_cache_estimate", {}).get("tokens", 8192)
    return min(reference, limit["context"])


def estimate_cache(model, estimator):
    tokens = cache_reference_tokens(model)
    is_chat = model["category"] == "llm"
    if is_chat:
        filename, size = model["file"], model["size"]
        if "ollama_tag" in model:
            url = f'{OLLAMA_REGISTRY}/{model["repository"].removeprefix("library/")}/blobs/sha256:{model["sha256"]}'
        else:
            url = f'https://huggingface.co/{model["repository"]}/resolve/{model["revision"]}/{quote(filename)}'
    else:
        file = next(file for file in model["files"] if file["file"] == model["entry_file"])
        filename, size, url = file["file"], file["size"], file["url"]

    def measure(header, mode):
        return subprocess.run([estimator, header, str(tokens), mode], capture_output=True, text=True, timeout=60)

    # llama.cpp's no-allocation measurement uses the header and tensor
    # descriptors. The sparse tail advertises the full artifact size.
    with tempfile.TemporaryDirectory() as directory:
        header = Path(directory) / filename
        for limit in (4 << 20, GGUF_HEADER_LIMIT):
            request = urllib.request.Request(url, headers={"Range": f"bytes=0-{limit - 1}"})
            with urllib.request.urlopen(request, timeout=30) as response:
                payload = response.read(limit)
            if not payload.startswith(b"GGUF"):
                raise ValueError("URL did not return a GGUF prefix")
            with header.open("wb") as output:
                output.write(payload)
                output.truncate(size)
            result = measure(header, "standard")
            if result.returncode == 0:
                standard = int(result.stdout)
                estimate = {"tokens": tokens, "standard_bytes": standard}
                if is_chat:
                    quantized = measure(header, "8-bit")
                    if quantized.returncode == 0 and int(quantized.stdout) < standard:
                        estimate["quantized_bytes"] = int(quantized.stdout)
                return estimate
        error = result.stderr.splitlines()
        raise ValueError(error[0] if error else f"estimator exited with status {result.returncode}")


def add_cache_estimates(catalog, estimator):
    def measure(model):
        try:
            return estimate_cache(model, estimator)
        except (OSError, ValueError, subprocess.TimeoutExpired) as error:
            print(f'{model["id"]}: {error}', file=sys.stderr)
            return None

    pins = catalog["local_chat"]["models"] + [
        model for model in catalog["local_decision"]["models"] if model.get("entry_file", "").endswith(".gguf")
    ]
    models = [model for model in pins if model.get("kv_cache_estimate", {}).get("tokens") != cache_reference_tokens(model)]
    measured = 0
    with ThreadPoolExecutor(max_workers=8) as pool:
        for model, estimate in zip(models, pool.map(measure, models), strict=True):
            if estimate is not None:
                model["kv_cache_estimate"] = estimate
                measured += 1
    print(f"Added cache estimates for {measured} of {len(models)} models")
    return measured > 0


def import_info(upstream, previous):
    providers = {}
    for catalog_id, upstream_id in PROVIDERS.items():
        models = upstream[upstream_id]["models"]
        if not isinstance(models, dict) or not models:
            raise ValueError(f"Empty or invalid provider: {upstream_id}")
        old_models = previous.get(catalog_id, {}).get("models", {})
        for model_id, model in models.items():
            known = old_models.get(model_id, {})
            for field in (*WEIGHT_FIELDS, "short_name", "catalog_only", "api_method", "source_url", "provider_listed_at", "access"):
                if field in known:
                    model[field] = known[field]
            if known.get("description_source_url") or not model.get("description"):
                for field in ("description", "description_source_url"):
                    if field in known:
                        model[field] = known[field]
            # Only a bundled review can enable request controls. Preserve reviewed
            # restrictions even when the aggregator advertises additional levels.
            for option in model.get("reasoning_options", []):
                option.pop("default", None)
            reviewed = known.get("reasoning_options")
            if reviewed == [] or any("default" in option for option in reviewed or []):
                model["reasoning_options"] = reviewed
            if known.get("release_date_source_url") or not model.get("release_date"):
                for field in RELEASE_FIELDS:
                    if field in known:
                        model[field] = known[field]
        # Discovery determines availability. Keep metadata for IDs used by saved sessions.
        # A fresh upstream entry replaces the unlisted flag if an ID returns.
        # Separately curated catalog-only models are outside this feed.
        retained = {
            key: value if key in models or value.get("catalog_only") else {**value, "unlisted": True}
            for key, value in old_models.items()
        }
        providers[catalog_id] = {"models": retained | models}
    return previous | providers


def check_short_names(catalog):
    def check(group, models):
        seen = {}
        for model in models:
            key = model.get("id", model.get("tag"))
            name = model.get("short_name")
            if not isinstance(name, str) or not name.strip() or name != name.strip():
                raise SystemExit(f"Set a short_name for {group}/{key}")
            if name.casefold() in seen:
                raise SystemExit(f"Duplicate short_name {name!r} for {group}/{key} and {seen[name.casefold()]}")
            seen[name.casefold()] = key

    for provider, data in catalog["model_info"]["providers"].items():
        check(provider, data["models"].values())
    for group in ("local_chat", "local_decision", "ollama_local"):
        check(group, catalog[group]["models"])
    check("remote_decision", catalog["remote_decision"].values())
    for model in catalog["ollama_local"]["models"]:
        check(model["id"], model.get("variants", []))


def check_version(base):
    before = json.loads(subprocess.check_output(["git", "show", f"{base}:{CATALOG}"], cwd=ROOT))
    after = json.loads((ROOT / CATALOG).read_text())
    check_short_names(after)
    previous = before.pop("catalog_version")
    current = after.pop("catalog_version")
    if type(current) is not int or current < 1:
        raise SystemExit("catalog_version must be a positive integer")
    if previous == "2026-08-25":
        # The pre-unification snapshot used a date string.
        previous = 0
    if current < previous or (before != after and current <= previous):
        raise SystemExit(f"Increase catalog_version above {previous} when changing the model catalog")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check-version", metavar="BASE", help="Check that changes since a Git revision increase catalog_version")
    mode.add_argument("--input", type=Path, help="Import an already downloaded models.dev API response")
    mode.add_argument("--capability-results", type=Path, metavar="LOG", help="Import checksum-matched Fritz probe results")
    mode.add_argument("--hugging-face", nargs="*", metavar="OWNER/REPO[:FILE]",
                      help="Refresh trending public GGUFs or pin selected Hugging Face files")
    mode.add_argument("--ollama", action="store_true", help="Refresh Ollama's local library listings")
    mode.add_argument("--ollama-native", type=Path, metavar="LLAMA_SOURCE",
                      help="Pin compatible chat GGUFs for the Ollama local library's reference variants")
    mode.add_argument("--estimate-kv-cache", type=Path, metavar="ESTIMATOR",
                      help="Measure missing KV cache estimates with fritz_cache_estimate")
    args = parser.parse_args()
    if args.check_version:
        check_version(args.check_version)
        return
    catalog_path = ROOT / CATALOG
    catalog = json.loads(catalog_path.read_text())
    if args.estimate_kv_cache:
        if not add_cache_estimates(catalog, args.estimate_kv_cache.resolve(strict=True)):
            return
    elif args.capability_results:
        if not apply_probe_results(catalog, args.capability_results):
            return
    elif args.hugging_face is not None:
        if not add_hub_pins(catalog, args.hugging_face):
            return
    elif args.ollama_native:
        if not add_native_ollama_pins(catalog, args.ollama_native):
            return
    elif args.ollama:
        listings = ollama_local()
        previous = {model["id"]: model for model in catalog.get("ollama_local", {}).get("models", [])}
        for model in listings["models"]:
            reviewed = previous.get(model["id"], {})
            for field in OLLAMA_REVIEWED_FIELDS:
                if field in reviewed:
                    model[field] = reviewed[field]
        if catalog.get("ollama_local") == listings:
            return
        catalog["ollama_local"] = listings
    else:
        if args.input:
            upstream = json.loads(args.input.read_text())
        else:
            with urllib.request.urlopen("https://models.dev/api.json", timeout=30) as response:
                upstream = json.load(response)
        previous = catalog["model_info"]["providers"]
        providers = import_info(upstream, previous)
        added = not args.input and add_hub_pins(catalog, [])
        if previous == providers and not added:
            return
        if previous != providers:
            catalog["model_info"] = {
                "source": "https://models.dev/api.json",
                "imported_at": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
                "currency": "USD",
                "unit": "per_million_tokens",
                "providers": providers,
            }
    catalog["catalog_version"] += 1
    encoded = json.dumps(catalog, indent=2, ensure_ascii=False, allow_nan=False) + "\n"
    temporary = catalog_path.with_suffix(".json.tmp")
    temporary.write_text(encoded)
    temporary.replace(catalog_path)


if __name__ == "__main__":
    main()
