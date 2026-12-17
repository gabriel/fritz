"""Offline tests for the normal catalog refresh against a synthetic public Hub."""
import datetime
import io
import json
import os
from pathlib import Path
import runpy
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch
from urllib.error import HTTPError

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "update-model-catalog.py"


def gguf(split_count, architecture=b"llama"):
    def string(value):
        return struct.pack("<Q", len(value)) + value

    fields = {
        b"general.architecture": architecture,
        b"general.file_type": 15,
        architecture + b".context_length": 16384,
        b"tokenizer.chat_template": b"{{ messages }}",
        b"split.count": split_count,
    }
    data = struct.pack("<4sIQQ", b"GGUF", 3, 1, len(fields))
    for key, value in fields.items():
        data += string(key)
        data += struct.pack("<II", 4, value) if isinstance(value, int) else struct.pack("<I", 8) + string(value)
    return data


class HubRefreshTests(unittest.TestCase):
    def test_feed_updates_preserve_short_names_and_reviewed_effort_choices(self):
        refresh = runpy.run_path(str(SCRIPT))["import_info"]
        choices = [{"type": "effort", "values": ["high"], "default": "high"}]
        previous = {"openrouter": {"models": {"known": {"reasoning_options": choices, "short_name": "Swift ↯"}}}}
        feeds = {key: {"models": {"example": {}}} for key in ("google", "anthropic", "openai")}
        feeds["openrouter"] = {"models": {
            model: {"reasoning_options": [{"type": "effort", "values": ["low", "high"], "default": "low"}]}
            for model in ("known", "new")
        }}
        models = refresh(feeds, previous)["openrouter"]["models"]
        self.assertEqual(models["known"]["short_name"], "Swift ↯")
        self.assertEqual(models["known"]["reasoning_options"], choices)
        self.assertNotIn("default", models["new"]["reasoning_options"][0])

    def test_nine_character_tool_id_templates_use_structured_emulation(self):
        capabilities = runpy.run_path(str(SCRIPT))["chat_capabilities"]
        template = "{% if tools %}{% if tool_call.id|length != 9 %}error{% endif %}{% endif %}"
        self.assertEqual(capabilities({"tokenizer.chat_template": template}, "Example"), ["Emulated tools"])
        self.assertEqual(capabilities({"tokenizer.chat_template": "{{ tools }}"}, "Example"), ["Native tools"])

    def test_qwen4_requires_a_lookup_table_and_reports_lazy_weights(self):
        read = runpy.run_path(str(SCRIPT))["gguf_metadata"]
        def tensor(name, offset):
            return struct.pack("<Q", len(name)) + name + struct.pack("<IQIQ", 1, 32, 0, offset)

        header = gguf(1, b"qwen4exp")
        with self.assertRaisesRegex(ValueError, "missing Qwen4"):
            read(header + tensor(b"output.weight", 0))
        header = header[:8] + struct.pack("<Q", 2) + header[16:]
        fields = read(header + tensor(b"per_layer_token_embd.weight", 0) + tensor(b"output.weight", 6 << 30))
        self.assertEqual(fields["disk_backed_weight_bytes"], 6 << 30)

    def test_capability_probe_is_bound_to_the_exact_weights_and_tool_mode(self):
        apply = runpy.run_path(str(SCRIPT))["apply_probe_results"]
        pin = {"id": "example", "sha256": "a" * 64, "capabilities": ["Emulated tools"]}
        catalog = {"local_chat": {"models": [pin]}}
        report = {"id": "example", "sha256": "a" * 64, "tool_mode": "emulated",
                  "structured_output": True, "tool_selection": False}
        with tempfile.TemporaryDirectory() as folder:
            log = Path(folder) / "probe.log"
            for change in ({"sha256": "b" * 64}, {"tool_mode": "native"}, {"tool_result": "yes"}):
                log.write_text("FRITZ_CAPABILITIES " + json.dumps(report | change))
                with self.assertRaises(ValueError):
                    apply(catalog, log)
                self.assertNotIn("capability_tests", pin)
            log.write_text("FRITZ_CAPABILITIES " + json.dumps(report))
            self.assertTrue(apply(catalog, log))
            self.assertEqual(pin["capability_tests"], {"structured_output": True, "tool_selection": False})
            self.assertNotIn("runtime_verified", pin)
            self.assertFalse(apply(catalog, log))

    def test_normal_refresh_keeps_unverified_single_files_and_preserves_verified_pins(self):
        revision = "a" * 40
        today = datetime.date.today().isoformat()
        models = [{"id": "publisher/" + name, "createdAt": today, "pipeline_tag": "text-generation"}
                  for name in ("missing", "large", "split", "gated", "projector", "duplicate", "draft")]
        origins = {key: {"models": {"example": {}}} for key in ("google", "anthropic", "openai", "openrouter")}

        def response(request, timeout):
            url = request if isinstance(request, str) else request.full_url
            if url.endswith("/missing"):
                raise HTTPError(url, 404, "unavailable", {}, None)
            if url == "https://models.dev/api.json":
                result = origins
            elif "/api/models?" in url:
                result = models
            elif "/tree/" in url:
                name = "mmproj-Q4_K_M.gguf" if "/projector/" in url else "large-Q4_K_M.gguf"
                if "/draft/" in url:
                    name = "dspark-Example-Q8_0.gguf"
                result = [{"path": name, "size": 90 << 30, "lfs": {"oid": "b" * 64, "size": 90 << 30},
                           "lastCommit": {"date": today, "id": revision}}]
            elif "/resolve/" in url:
                self.assertNotIn("/draft/", url)
                self.assertIn("/resolve/" + revision + "/", url)
                self.assertTrue(request.get_header("Range").startswith("bytes=0-"))
                return io.BytesIO(gguf(2 if "/split/" in url else 1))
            else:
                result = {"sha": revision, "gated": url.endswith("/gated")}
            return io.BytesIO(json.dumps(result).encode())

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            path = root / "catalog.json"
            path.write_text(json.dumps({"catalog_version": 1, "local_chat": {"models": []},
                                        "model_info": {"providers": {}}}))
            (root / "include").mkdir()
            (root / "src").mkdir()
            (root / "include/llama.h").write_text("LLAMA_FTYPE_MOSTLY_Q4_K_M = 15,")
            (root / "src/llama-arch.cpp").write_text('{ LLM_ARCH_LLAMA, "llama" }')
            main = runpy.run_path(str(SCRIPT))["main"]
            with patch.dict(main.__globals__, CATALOG=path), patch.dict(os.environ, FRITZ_LLAMA_SOURCE=directory), \
                    patch.object(sys, "argv", [str(SCRIPT)]), patch("urllib.request.urlopen", response):
                main()
                catalog = json.loads(path.read_text())
                (model,) = catalog["local_chat"]["models"]
                self.assertEqual(model["repository"], "publisher/large")
                self.assertEqual(model["limit"]["context"], 16384)
                self.assertNotIn("automatic_target", model["limit"])
                self.assertFalse(model["runtime_verified"])
                model["runtime_verified"] = True
                path.write_text(json.dumps(catalog))
                main()
                self.assertEqual(json.loads(path.read_text()), catalog)
                with patch.object(sys, "argv", [str(SCRIPT), "--hugging-face", "publisher/large:large-Q4_K_M.gguf"]):
                    main()
                    self.assertEqual(json.loads(path.read_text()), catalog)
                with patch.object(sys, "argv", [str(SCRIPT), "--hugging-face", "publisher/split"]):
                    with self.assertRaisesRegex(SystemExit, "split"):
                        main()
                    self.assertEqual(json.loads(path.read_text()), catalog)


if __name__ == "__main__":
    unittest.main()
