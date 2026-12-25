#pragma once

#include <algorithm>
#include <cstdint>
#include <optional>

// Shared with ContextFit in native.rs.
enum class ContextFit : int32_t { fixed, automatic, adaptive };

struct ChatBudget {
    uint64_t system_available;
    uint64_t metal_available;
    uint64_t metal_recommended;

    // Device allocations also occupy unified memory. A state transfer keeps
    // the current weights and needs temporary host storage during the copy.
    constexpr bool fits(ContextFit fit, uint64_t buffers, uint64_t device_buffers, uint64_t transfer = 0) const {
        constexpr uint64_t gib = 1ULL << 30;
        if (transfer && (fit != ContextFit::adaptive || transfer > 3 * gib / 4)) return false;
        const bool fixed = fit == ContextFit::fixed;
        const uint64_t metal_reserve = fixed ? gib : std::max(4 * gib, metal_recommended / 4);
        if (metal_available < metal_reserve ||
            (fixed ? buffers : device_buffers) > metal_available - metal_reserve) return false;
        if (fixed) return true;
        // Leave extra headroom for the host app, checkpoints and first touches
        // of mapped weights, plus another GiB when replacing an active context.
        const auto reserve = fit == ContextFit::automatic ? gib : (transfer ? 3 * gib : 2 * gib);
        return system_available >= reserve + transfer && buffers <= system_available - reserve - transfer;
    }
};

struct ChatAllocation {
    uint32_t context;
    uint32_t ubatch;
    bool quantized;
};

// Probe only. Weights are loaded once, after a specific configuration fits.
// At equal context, prefer standard precision, then a faster physical batch.
template<class Probe>
constexpr std::optional<ChatAllocation> fit_chat_context(uint32_t target, uint32_t minimum, bool quantized,
                                                       bool adaptive, bool inkling_loop, Probe fits) {
    const ChatAllocation preferred{target, 512, quantized};
    if (adaptive && !inkling_loop && fits(preferred)) return preferred;

    // Smaller physical batches reduce scratch space without changing the logical
    // batch or context. Keep the existing Inkling strategy for non-adaptive hosts.
    const uint32_t batch = adaptive || inkling_loop ? 128 : 512;
    auto choose = [&](uint32_t context) -> std::optional<ChatAllocation> {
        ChatAllocation candidate{context, batch, quantized};
        if (fits(candidate)) return candidate;
        if (adaptive && !quantized) {
            candidate.quantized = true;
            if (fits(candidate)) return candidate;
        }
        return std::nullopt;
    };

    // llama.cpp rounds single-sequence contexts up to blocks of 256 tokens.
    // Preserve exact bounds when either the model or the caller sets a limit.
    constexpr uint32_t step = 256;
    uint32_t lower = target;
    uint32_t upper = target;
    auto choice = choose(lower);
    while (!choice) {
        if (lower == minimum) return std::nullopt;
        upper = lower;
        lower = std::max(lower / 2 / step * step, minimum);
        choice = choose(lower);
    }
    while (lower / step < (upper - 1) / step) {
        const auto mid = lower + (upper - lower) / 2;
        const auto candidate = std::max(mid / step, lower / step + 1) * step;
        if (auto larger = choose(candidate)) {
            choice = larger;
            lower = candidate;
        } else {
            upper = candidate;
        }
    }
    // After unloading a large model, macOS wired-page accounting can lag
    // behind Metal. Recheck the faster batch even if the initial probe failed.
    if (choice->ubatch != preferred.ubatch) {
        auto faster = *choice;
        faster.ubatch = preferred.ubatch;
        if (fits(faster)) return faster;
    }
    return choice;
}
