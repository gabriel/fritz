import Foundation

/// A one-layer GGUF v3 fixture for the real Swift → Rust → llama.cpp path.
/// The template emits a different final cue for a follow-up. Zero attention
/// and feed-forward weights leave the last embedding untouched. The output
/// projection maps the two cues to “OK” / “Again”, then maps either to EOS.
enum TinyModel {
    static func write(to url: URL) throws {
        let template = #"{% for m in messages %}{{ m.role + ': ' + m.content + '\n' }}{% endfor %}{% if add_generation_prompt %}{{ 'assistant: ' }}{% if messages|length > 1 %}B{% else %}A{% endif %}{% endif %}"#
        let tokens = ["<unk>", "<s>", "</s>", "OK", "Again", "A", "B"] + (0...255).map {
            String(format: "<0x%02X>", $0)
        }
        var metadata = Data()
        var keys = 0
        func key(_ name: String, _ type: UInt32) {
            keys += 1
            metadata.string(name)
            metadata.integer(type)
        }
        for (keyName, value) in [("general.architecture", "llama"), ("tokenizer.ggml.model", "llama"),
                                 ("tokenizer.chat_template", template)] {
            key(keyName, 8)
            metadata.string(value)
        }
        for (name, value) in [("context_length", 1024), ("embedding_length", 64), ("block_count", 1),
                              ("attention.head_count", 1), ("feed_forward_length", 128)] {
            key("llama." + name, 4)
            metadata.integer(UInt32(value))
        }
        key("llama.attention.layer_norm_rms_epsilon", 6)
        metadata.integer(Float(0.00001).bitPattern)
        key("tokenizer.ggml.tokens", 9)
        metadata.integer(UInt32(8))
        metadata.integer(UInt64(tokens.count))
        for token in tokens { metadata.string(token) }
        key("tokenizer.ggml.token_type", 9)
        metadata.integer(UInt32(5))
        metadata.integer(UInt64(tokens.count))
        for type in [2, 3, 3, 1, 1, 1, 1] + Array(repeating: 6, count: 256) {
            metadata.integer(UInt32(type))
        }

        var tensors = Data()
        var weights = Data()
        var count = 0
        func tensor(_ name: String, _ dimensions: [Int], _ populate: (inout [Float]) -> Void = { _ in }) {
            count += 1
            tensors.string(name + ".weight")
            tensors.integer(UInt32(dimensions.count))
            for dimension in dimensions { tensors.integer(UInt64(dimension)) }
            tensors.integer(UInt32(0)) // GGML_TYPE_F32
            tensors.integer(UInt64(weights.count))
            var values = [Float](repeating: dimensions.count == 1 ? 1 : 0, count: dimensions.reduce(1, *))
            populate(&values)
            values.withUnsafeBytes { weights.append(contentsOf: $0) }
        }
        tensor("token_embd", [64, tokens.count]) { values in
            for i in tokens.indices {
                let channel = (i == 3 || i == 4) ? 2 : (i == 6 ? 1 : 0)
                values[i * 64 + channel] = 1
            }
        }
        tensor("output", [64, tokens.count]) { values in
            values[3 * 64] = 1
            values[4 * 64 + 1] = 1
            values[2 * 64 + 2] = 1
        }
        for name in ["output_norm", "blk.0.attn_norm", "blk.0.ffn_norm"] { tensor(name, [64]) }
        for name in ["attn_q", "attn_k", "attn_v", "attn_output"] { tensor("blk.0." + name, [64, 64]) }
        for name in ["ffn_gate", "ffn_up"] { tensor("blk.0." + name, [64, 128]) }
        tensor("blk.0.ffn_down", [128, 64])

        var file = Data("GGUF".utf8)
        file.integer(UInt32(3))
        file.integer(UInt64(count))
        file.integer(UInt64(keys))
        file.append(metadata)
        file.append(tensors)
        while !file.count.isMultiple(of: 32) { file.append(0) }
        file.append(weights)
        try file.write(to: url)
    }
}

private extension Data {
    mutating func integer<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func string(_ value: String) {
        integer(UInt64(value.utf8.count))
        append(contentsOf: value.utf8)
    }
}
