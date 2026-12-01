#!/usr/bin/env python3
"""Import public model metadata into Fritz's catalog without changing verified models."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import datetime
from html import unescape
import json
from pathlib import Path
import re
import subprocess
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
CATALOG = Path("Sources/Fritz/ModelCatalog.json")
PROVIDERS = {"openai": "openai", "anthropic": "anthropic", "gemini": "google", "openrouter": "openrouter"}
OLLAMA_SITE = "https://ollama.com"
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


def import_info(upstream):
    providers = {}
    for rel_id, upstream_id in PROVIDERS.items():
        models = upstream[upstream_id]["models"]
        if not isinstance(models, dict) or not models:
            raise ValueError(f"Empty or invalid provider: {upstream_id}")
        providers[rel_id] = {"models": models}
    return providers


def check_version(base):
    before = json.loads(subprocess.check_output(["git", "show", f"{base}:{CATALOG}"], cwd=ROOT))
    after = json.loads((ROOT / CATALOG).read_text())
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
    mode.add_argument("--ollama", action="store_true", help="Refresh Ollama's local library listings")
    args = parser.parse_args()
    if args.check_version:
        check_version(args.check_version)
        return
    catalog_path = ROOT / CATALOG
    catalog = json.loads(catalog_path.read_text())
    if args.ollama:
        listings = ollama_local()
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
        imported = import_info(upstream)
        for provider, entry in imported.items():
            old_models = previous.get(provider, {}).get("models", {})
            for model_id, model in entry["models"].items():
                weights_url = old_models.get(model_id, {}).get("weights_url")
                if weights_url:
                    model["weights_url"] = weights_url
        # Providers outside the Models.dev import map are sourced separately.
        providers = previous | imported
        if previous == providers:
            return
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
