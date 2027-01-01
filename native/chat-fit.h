#pragma once

#include <algorithm>
#include <cstdint>
#include <dispatch/dispatch.h>
#include <optional>

// Shared with ContextFit in native.rs.
enum class ContextFit : int32_t { fixed, automatic, adaptive, pageable, exact_128, exact_512 };

constexpr uint32_t exact_microbatch(ContextFit fit) {
    return fit == ContextFit::exact_128 ? 128 : fit == ContextFit::exact_512 ? 512 : 0;
}

// Shared with LoadWarning in native.rs. Only the foreground retry reports
// a specific shortage, after the ordinary fitting options are exhausted.
struct LoadWarning {
    uint64_t required = 0;
    uint64_t limit = 0;
    enum Reason : int32_t { none = 0, over_budget = 1, try_q8 = 2, system = 3, metal = 4, pressure = 5 } reason = none;
};

// Mach includes speculative pages in both free_count and external_page_count.
constexpr uint64_t chat_reclaimable_pages(uint64_t free_count, uint64_t speculative,
                                          uint64_t external, uint64_t purgeable) {
    const auto unused = free_count - std::min(free_count, speculative);
    return unused + external + purgeable;
}

struct ChatAllocation {
    static constexpr uint32_t block = 256;
    uint32_t context;
    uint32_t ubatch;
    bool quantized;
};

// Shared with FitEstimate in native.rs. These are preflight numbers, not
// measurements of the allocated buffers returned by llama.cpp.
struct FitEstimate {
    uint64_t system_bytes, system_limit_bytes, metal_bytes, metal_limit_bytes, transfer_bytes;
    uint32_t context_tokens, microbatch_tokens;
    bool quantized, pageable, expanded_metal;
    bool checked_after_load = false;
    uint32_t minimum_context_tokens = 0, target_context_tokens = 0;
    uint64_t context_system_limit_bytes = 0, context_metal_limit_bytes = 0;
};

// Metal is a subset of the total. Separate weights so a second measurement
// with the model resident only charges the new context and compute buffers.
struct ChatBuffers {
    uint64_t weights = 0, device_weights = 0;
    uint64_t context = 0, device_context = 0;
};

struct ChatBudget {
    static constexpr uint64_t gib = 1ULL << 30;
    uint64_t system_available;
    uint64_t metal_available;
    uint64_t metal_recommended;
    uint64_t reclaimable = 0;
    bool normal_pressure = false;

    // The host can page out some private memory. Only free, file-backed
    // and purgeable pages can justify a larger Metal working set.
    constexpr ChatBudget pageable(uint64_t physical, uint64_t available, uint64_t free_and_cached, int pressure) const {
        const bool normal = pressure == DISPATCH_MEMORYPRESSURE_NORMAL;
        const auto host = normal || pressure == DISPATCH_MEMORYPRESSURE_WARN
            ? std::min({physical, available, system_available + physical / 4}) : 0;
        return {host, metal_available, metal_recommended,
                std::min({host, system_available, free_and_cached}), normal};
    }

    constexpr uint64_t metal_limit(ContextFit fit) const {
        auto remaining = [&](uint64_t reserve) { return metal_available - std::min(metal_available, reserve); };
        if (fit == ContextFit::fixed) return remaining(gib);
        const auto ordinary = remaining(std::max(4 * gib, metal_recommended / 4));
        if (fit != ContextFit::pageable || !normal_pressure) return ordinary;
        // Leave room for overlapping Metal views of large mapped tensors
        // and allocations outside llama.cpp's buffer estimate.
        const auto expanded = remaining(std::max(2 * gib, metal_recommended * 3 / 20));
        return std::max(ordinary, std::min(expanded, reclaimable));
    }

    static constexpr uint64_t host_reserve(ContextFit fit, uint64_t transfer) {
        // Leave room for the app, checkpoints and first touches of mapped
        // weights, plus another GiB when replacing an active context.
        return (fit == ContextFit::automatic ? gib : (transfer ? 3 * gib : 2 * gib)) + transfer;
    }

    constexpr uint64_t system_limit(ContextFit fit, uint64_t transfer) const {
        return system_available - std::min(system_available, host_reserve(fit, transfer));
    }

    // Optional growth must leave 3 GiB even on the first turn, when there
    // is no state to transfer. Never use pageable app memory or raised Metal.
    constexpr ChatBudget idle_growth(uint64_t transfer) const {
        const auto extra = transfer ? 0 : gib;
        return {normal_pressure ? reclaimable - std::min(reclaimable, extra) : 0,
                metal_available, metal_recommended};
    }

    // Device allocations also occupy unified memory. A state transfer keeps
    // the current weights and needs temporary host storage during the copy.
    constexpr LoadWarning check(ContextFit fit, uint64_t buffers, uint64_t device_buffers, uint64_t transfer = 0) const {
        if (transfer && (fit != ContextFit::adaptive || transfer > 3 * gib / 4)) return {0, 0, LoadWarning::over_budget};
        if (fit == ContextFit::pageable && !system_available) return {0, 0, LoadWarning::pressure};
        const auto host = system_limit(fit, transfer);
        if (fit != ContextFit::fixed && (system_available < host_reserve(fit, transfer) || buffers > host)) {
            return {buffers, host, LoadWarning::system};
        }
        const auto device = fit == ContextFit::fixed ? buffers : device_buffers;
        const auto limit = metal_limit(fit);
        if (!metal_available || device > limit) return {device, limit, LoadWarning::metal};
        return {};
    }

    constexpr bool fits(ContextFit fit, uint64_t buffers, uint64_t device_buffers,
                        uint64_t transfer = 0, LoadWarning * warning = nullptr) const {
        const auto result = check(fit, buffers, device_buffers, transfer);
        // The retry measures the compact cache first. Preserve its shortage
        // even if a larger, standard cache is tried afterwards.
        if (warning && warning->reason == LoadWarning::none) *warning = result;
        return result.reason == LoadWarning::none;
    }

    constexpr bool probe(ContextFit fit, ChatAllocation candidate, uint64_t buffers, uint64_t device_buffers,
                         uint64_t transfer, LoadWarning * warning, FitEstimate & estimate) const {
        const bool accepted = fits(fit, buffers, device_buffers, transfer, warning);
        // The search keeps the last successful candidate. Failed larger probes
        // must not replace it. If no candidate fits, keep the first compact one
        // alongside the matching LoadWarning.
        if ((fit == ContextFit::adaptive || fit == ContextFit::pageable) &&
            (accepted || !estimate.context_tokens)) {
            const auto limit = metal_limit(fit);
            estimate = {buffers, system_limit(fit, transfer), device_buffers, limit, transfer,
                        candidate.context, candidate.ubatch, candidate.quantized,
                        fit == ContextFit::pageable, limit > metal_limit(ContextFit::adaptive)};
        }
        return accepted;
    }

    // Only the minimum window may rely on paging. Keep the original limits
    // on the whole load and independently check the remaining cost against
    // free/cached pages and Metal after llama.cpp has mapped the weights.
    constexpr bool probe_loaded(ChatAllocation plan, ChatBuffers bytes, FitEstimate & estimate) const {
        const auto remaining = [](uint64_t total, uint64_t used) { return total - std::min(total, used); };
        const auto system = std::min(remaining(estimate.system_limit_bytes, bytes.weights),
                                     remaining(reclaimable, host_reserve(ContextFit::pageable, 0)));
        const auto metal = std::min(remaining(estimate.metal_limit_bytes, bytes.device_weights),
                                    metal_limit(ContextFit::pageable));
        const bool accepted = system && metal && bytes.context <= system && bytes.device_context <= metal;
        if (accepted || estimate.context_tokens == estimate.minimum_context_tokens) {
            estimate.checked_after_load = true;
            estimate.context_system_limit_bytes = system;
            estimate.context_metal_limit_bytes = metal;
        }
        if (accepted) {
            estimate.system_bytes = bytes.weights + bytes.context;
            estimate.metal_bytes = bytes.device_weights + bytes.device_context;
            estimate.context_tokens = plan.context;
        }
        return accepted;
    }
};

// A minimum-window retry can land mid-block. Use the remainder that
// llama.cpp actually allocated, bounded by the caller's original target.
constexpr uint32_t chat_capacity(ContextFit fit, uint32_t target, uint32_t selected, uint32_t allocated) {
    return std::min(allocated, fit == ContextFit::pageable ? target : selected);
}

// llama.cpp rounds single-sequence contexts up to blocks of 256 tokens.
// Preserve exact bounds when either the model or the caller sets a limit.
template<class Choose>
constexpr std::optional<ChatAllocation> search_chat_context(uint32_t target, uint32_t minimum, Choose choose) {
    constexpr uint32_t step = ChatAllocation::block;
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
    return choice;
}

// Leave the old context in place while measuring and preparing a larger
// one. A budget change or failed probe simply defers this optional resize.
template<class ReadBudget, class Measure>
constexpr std::optional<ChatAllocation> fit_idle_growth(uint32_t minimum, uint32_t target, bool quantized,
        uint64_t transfer, FitEstimate & estimate, ReadBudget current, Measure measure) {
    auto budget = current().idle_growth(transfer);
    auto choose = [&](uint32_t context) -> std::optional<ChatAllocation> {
        if (!budget.fits(ContextFit::adaptive, 1, 1, transfer)) return std::nullopt;
        const ChatAllocation plan{context, 128, quantized};
        const auto bytes = measure(plan);
        budget = current().idle_growth(transfer);
        if (!budget.probe(ContextFit::adaptive, plan, bytes.context, bytes.device_context, transfer, nullptr, estimate)) {
            return std::nullopt;
        }
        return plan;
    };
    const auto choice = search_chat_context(target, minimum, choose);
    if (!choice || !budget.probe(ContextFit::adaptive, *choice, estimate.system_bytes,
                                 estimate.metal_bytes, transfer, nullptr, estimate)) return std::nullopt;
    estimate.minimum_context_tokens = minimum;
    estimate.target_context_tokens = target;
    return choice;
}

// Keep the admitted precision and microbatch. No second weight load or live
// trial contexts. A failed optional probe leaves the approved floor intact.
template<class ReadBudget, class Measure>
constexpr ChatAllocation fit_loaded_context(ChatAllocation floor, ChatBuffers base, FitEstimate & estimate,
                                            ReadBudget current, Measure measure) {
    const auto preflight = estimate;
    auto budget = current();
    auto target = estimate.target_context_tokens;
    for (int pass = 0; pass < 2 && target > floor.context; ++pass) {
        estimate = preflight;
        if (!budget.probe_loaded(floor, base, estimate)) return floor;
        auto selected = base;
        auto choose = [&](uint32_t context) -> std::optional<ChatAllocation> {
            if (context == floor.context) return floor;
            if (budget.reclaimable <= ChatBudget::host_reserve(ContextFit::pageable, 0)) return std::nullopt;
            const ChatAllocation plan{context, floor.ubatch, floor.quantized};
            const auto bytes = measure(plan);
            // Wiring and cache reclamation can continue during the probe.
            budget = current();
            if (!budget.probe_loaded(plan, bytes, estimate)) return std::nullopt;
            selected = bytes;
            return plan;
        };
        const auto choice = *search_chat_context(target, floor.context, choose);
        if (choice.context == floor.context) return floor;
        if (budget.probe_loaded(choice, selected, estimate)) return choice;
        // A later probe invalidated an earlier success. Search below it once
        // instead of discarding all the room between that window and the floor.
        target = (choice.context - 1) / ChatAllocation::block * ChatAllocation::block;
    }
    estimate = preflight;
    budget.probe_loaded(floor, base, estimate);
    return floor;
}

// Probe only. Weights are loaded once, after a specific configuration fits.
// At equal context, prefer standard precision, then a faster physical batch.
template<class Probe>
constexpr std::optional<ChatAllocation> fit_chat_context(uint32_t target, uint32_t minimum, bool quantized,
                                                       ContextFit fit, bool inkling_loop, Probe fits) {
    if (const auto batch = exact_microbatch(fit)) {
        const ChatAllocation requested{target, batch, quantized};
        if (fits(requested)) return requested;
        return std::nullopt;
    }
    // Spend pageable memory only on the minimum window and smallest batch.
    // Prefer the lighter cache, but some architectures cannot use it.
    if (fit == ContextFit::pageable) {
        ChatAllocation compact{minimum, 128, true};
        if (fits(compact)) return compact;
        if (!quantized) {
            compact.quantized = false;
            if (fits(compact)) return compact;
        }
        return std::nullopt;
    }
    const bool adaptive = fit == ContextFit::adaptive;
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

    auto choice = search_chat_context(target, minimum, choose);
    if (!choice) return std::nullopt;
    // After unloading a large model, macOS wired-page accounting can lag
    // behind Metal. Recheck the faster batch even if the initial probe failed.
    if (choice->ubatch != preferred.ubatch) {
        auto faster = *choice;
        faster.ubatch = preferred.ubatch;
        if (fits(faster)) return faster;
    }
    return choice;
}
