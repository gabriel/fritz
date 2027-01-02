// Exercise the production search with fixed budgets, without putting the test
// host under memory pressure. Compile with -fsyntax-only in the runtime suite.
#include "../native/chat-fit.h"
#include <utility>

namespace {
constexpr uint64_t gib = 1ULL << 30;
constexpr uint64_t state = 3 * gib / 4;
constexpr ChatBudget resize{6 * gib, 9 * gib, 24 * gib};
static_assert(resize.fits(ContextFit::adaptive, 2 * gib, 2 * gib, state));
static_assert(!resize.fits(ContextFit::adaptive, 2 * gib, 2 * gib, state + 1));
static_assert(!resize.fits(ContextFit::adaptive, 3 * gib, 2 * gib, state));
static_assert(!resize.fits(ContextFit::adaptive, 4 * gib, 3 * gib + 1));
static_assert(resize.fits(ContextFit::adaptive, 4 * gib, 3 * gib));
static_assert(!resize.fits(ContextFit::adaptive, 4 * gib + 1, 3 * gib));
static_assert(!resize.fits(ContextFit::automatic, 2 * gib, 2 * gib, state));
static_assert(resize.fits(ContextFit::automatic, 5 * gib, 3 * gib));
static_assert(resize.fits(ContextFit::fixed, 8 * gib, 8 * gib));
static_assert(!ChatBudget{0, 0, 0}.fits(ContextFit::adaptive, 1, 1));

// The Mac mini could reload the 64K fixture with 2.99 GiB available, but
// even a one-byte state transfer would exceed the host budget.
constexpr ChatBudget tight_host{299 * gib / 100, 7 * gib, 7 * gib};
static_assert(tight_host.fits(ContextFit::adaptive, 303881472, 17568512));
static_assert(tight_host.check(ContextFit::adaptive, 1, 1, 1).reason == LoadWarning::system);

// Muse Glimmer 1.5 UD-IQ3_XXS, measured at 4096 tokens and a 128-token
// microbatch. A 32 GiB Mac can show 61% available with only 11 GiB immediate.
constexpr uint64_t muse = 13366328320ULL;
constexpr uint64_t device = 12594124800ULL;
constexpr ChatBudget desktop{11 * gib, 24 * gib, 24 * gib};
constexpr auto retry_budget = desktop.pageable(32 * gib, 39 * gib / 2, 10 * gib, DISPATCH_MEMORYPRESSURE_NORMAL);
static_assert(retry_budget.system_available == 19 * gib);
static_assert(!ChatBudget{11 * gib, 24 * gib, 24 * gib}.fits(ContextFit::adaptive, muse, device));
static_assert(retry_budget.fits(ContextFit::pageable, muse, device));
static_assert(!ChatBudget{19 * gib, 17 * gib, 24 * gib}.fits(ContextFit::pageable, muse, device));
static_assert(!ChatBudget{muse + 2 * gib - 1, 24 * gib, 24 * gib}.fits(ContextFit::pageable, muse, device));
static_assert(desktop.pageable(32 * gib, 14 * gib, 10 * gib, DISPATCH_MEMORYPRESSURE_WARN).system_available == 14 * gib);
static_assert(desktop.pageable(32 * gib, 19 * gib, 10 * gib, DISPATCH_MEMORYPRESSURE_CRITICAL).system_available == 0);
static_assert(desktop.pageable(32 * gib, 19 * gib, 10 * gib, 0).system_available == 0);

// On this 24 GiB M4 Pro, Mistral Small Q4_K_M needed 75.44% of the Metal
// recommendation, Muse INT4 79.48% and Qwen4 IQ3_XXS 81.92% at 4K.
constexpr auto normal = DISPATCH_MEMORYPRESSURE_NORMAL;
constexpr auto warn = DISPATCH_MEMORYPRESSURE_WARN;
// A cached page moving into the speculative queue must not raise the budget.
static_assert(chat_reclaimable_pages(10, 0, 100, 5) == 115);
static_assert(chat_reclaimable_pages(50, 40, 100, 5) == 115);
static_assert(chat_reclaimable_pages(0, 1, 100, 5) == 105);
constexpr uint64_t metal = 1776 * gib / 100;
constexpr ChatBudget laptop{16 * gib, metal, metal};
constexpr auto raised = laptop.pageable(24 * gib, 18 * gib, 15 * gib, normal);
constexpr uint64_t q4 = 14835 * gib / 1000, q4_device = 14116 * gib / 1000;
static_assert(!raised.fits(ContextFit::adaptive, q4, q4_device));
static_assert(!raised.fits(ContextFit::automatic, q4, q4_device));
static_assert(raised.fits(ContextFit::pageable, q4, q4_device));
static_assert(raised.fits(ContextFit::pageable, 13762 * gib / 1000, 13399 * gib / 1000));
static_assert(raised.fits(ContextFit::pageable, 15058 * gib / 1000, 14550 * gib / 1000));
static_assert(!laptop.pageable(24 * gib, 18 * gib, 15 * gib, warn).fits(ContextFit::pageable, q4, q4_device));
static_assert(laptop.pageable(24 * gib, 18 * gib, q4_device - 1, normal).fits(ContextFit::pageable, q4, q4_device));
static_assert(!laptop.pageable(24 * gib, q4 + 2 * gib - 1, 15 * gib, normal).fits(ContextFit::pageable, q4, q4_device));
static_assert(laptop.pageable(24 * gib, 18 * gib, 0, warn).fits(ContextFit::pageable, muse, device));

// Simulate a 24 GiB Mac with a 14.08 GiB immediate estimate and 14.65 GiB
// free + cached. A 66 MiB shortfall here used to block the foreground retry.
constexpr auto immediate = 1408 * gib / 100;
constexpr auto mini = ChatBudget{immediate, metal, metal}.pageable(24 * gib, 20 * gib, 1465 * gib / 100, normal);
static_assert(mini.fits(ContextFit::pageable, 15 * gib, immediate + 66 * (1ULL << 20)));
static_assert(mini.fits(ContextFit::pageable, 18 * gib, metal));
static_assert(mini.check(ContextFit::pageable, 18 * gib, metal + 1).reason == LoadWarning::metal);
static_assert(mini.check(ContextFit::pageable, 18 * gib + 1, metal).reason == LoadWarning::system);

// The backend has already deducted 1 GiB of existing device allocations.
constexpr auto busy = ChatBudget{20 * gib, 19 * gib, 20 * gib}.pageable(32 * gib, 22 * gib, 19 * gib, normal);
static_assert(busy.fits(ContextFit::pageable, 20 * gib, 19 * gib));
static_assert(!busy.fits(ContextFit::pageable, 20 * gib, 19 * gib + 1));
static_assert(!ChatBudget{0, 0, 0}.fits(ContextFit::fixed, 0, 0));

// A failed optional cache must not replace the more useful compact estimate.
constexpr auto shortage() {
    LoadWarning warning{};
    const auto budget = laptop.pageable(24 * gib, 18 * gib, 15 * gib, warn);
    FitEstimate estimate{};
    budget.probe(ContextFit::pageable, {4096, 128, true}, q4, q4_device, 0, &warning, estimate);
    budget.probe(ContextFit::pageable, {4096, 128, false}, 17 * gib, 16 * gib, 0, &warning, estimate);
    return std::pair{warning, estimate};
}
static_assert(shortage().first.reason == LoadWarning::metal && shortage().first.required == q4_device);
static_assert(shortage().first.limit == metal - metal / 4);
static_assert(shortage().second.quantized && shortage().second.pageable);
static_assert(shortage().second.metal_bytes == q4_device && shortage().second.metal_limit_bytes == shortage().first.limit);
static_assert(shortage().second.system_bytes == q4 && shortage().second.system_limit_bytes == 16 * gib);

// The search can reject a larger window after accepting a smaller one.
constexpr auto fitted() {
    FitEstimate estimate{};
    const auto selected = fit_chat_context(32768, 4096, false, ContextFit::adaptive, false,
        [&](ChatAllocation plan) {
            const auto bytes = plan.context * (gib / 1024) + (plan.ubatch == 512 ? gib : 0);
            return laptop.probe(ContextFit::adaptive, plan, bytes, bytes, 0, nullptr, estimate);
        });
    return std::pair{*selected, estimate};
}
static_assert(fitted().second.context_tokens == fitted().first.context);
static_assert(fitted().second.microbatch_tokens == fitted().first.ubatch);
static_assert(fitted().second.system_bytes <= fitted().second.system_limit_bytes);
static_assert(fitted().second.metal_bytes <= fitted().second.metal_limit_bytes);
static_assert(raised.check(ContextFit::pageable, 17 * gib, q4_device).reason == LoadWarning::system);
static_assert(raised.check(ContextFit::pageable, 17 * gib, q4_device).limit == 16 * gib);
static_assert(laptop.pageable(24 * gib, 18 * gib, 15 * gib, DISPATCH_MEMORYPRESSURE_CRITICAL)
                  .check(ContextFit::pageable, muse, device).reason == LoadWarning::pressure);

constexpr auto retry = fit_chat_context(32768, 4096, false, ContextFit::pageable, false,
    [](ChatAllocation) { return true; });
static_assert(retry->context == 4096 && retry->ubatch == 128 && retry->quantized);

// Muse UD-IQ3_XXS with Q8 at a 128-token microbatch. llama.cpp measured
// these same per-block increments at 4K, 8K, 16K and 32K.
constexpr ChatBuffers muse_buffers(uint32_t tokens) {
    const auto blocks = (tokens - 4096) / 256;
    return {13111281664, 12354813952, 255046656 + blocks * 7503872ULL, 239310848 + blocks * 7372800ULL};
}
constexpr auto loaded_budget(uint64_t cached, int pressure = normal,
                             uint64_t gpu = 24 * gib - muse_buffers(4096).device_weights) {
    return ChatBudget{cached, gpu, 24 * gib}.pageable(32 * gib, 766 * gib / 100, cached, pressure);
}
constexpr auto after_weights(ChatBudget loaded, ChatBudget initial = retry_budget,
                             std::optional<ChatBudget> changed = std::nullopt, unsigned after_reads = 1) {
    FitEstimate estimate{};
    initial.probe(ContextFit::pageable, *retry, muse, device, 0, nullptr, estimate);
    estimate.minimum_context_tokens = 4096;
    estimate.target_context_tokens = 32768;
    unsigned reads = 0;
    const auto choice = fit_loaded_context(*retry, muse_buffers(4096), estimate, [&] {
        if (changed && ++reads > after_reads) return *changed;
        return loaded;
    }, [](ChatAllocation plan) { return muse_buffers(plan.context); });
    return std::pair{choice, estimate};
}
// 7.66 GiB includes 3.50 GiB of pageable app memory. The remaining
// 4.16 GiB can fund 32K without paging again or charging for weights twice.
constexpr auto reported = loaded_budget(416 * gib / 100);
// An idle growth has to coexist with the current context. Count the entire
// replacement, its temporary state, and the reserve against fresh readings.
constexpr auto idle(ChatBudget first, uint64_t transfer, ChatBudget latest) {
    FitEstimate estimate{};
    auto choice = fit_idle_growth(5120, 32768, true, transfer, estimate,
        [&, reads = 0]() mutable { return reads++ == 0 ? first : latest; },
        [](ChatAllocation plan) { return muse_buffers(plan.context); });
    return std::pair{choice, estimate};
}
constexpr auto expanded = idle(reported, gib / 16, reported);
static_assert(expanded.first->context == 32768 && expanded.first->ubatch == 128 && expanded.first->quantized);
static_assert(expanded.second.system_bytes == muse_buffers(32768).context);
static_assert(expanded.second.transfer_bytes == gib / 16);
static_assert(expanded.second.system_limit_bytes == reported.reclaimable - 3 * gib - gib / 16);
constexpr auto just16 = loaded_budget(3 * gib + muse_buffers(16384).context);
static_assert(idle(reported, 0, just16).first->context == 16384);
static_assert(idle(reported, 0, loaded_budget(4 * gib, normal, 6 * gib + muse_buffers(8192).device_context))
                  .first->context == 8192);
static_assert(!idle(reported, 0, loaded_budget(3 * gib)).first);
static_assert(!idle(reported, 0, loaded_budget(6 * gib, warn)).first);
static_assert(!idle(reported, 0, loaded_budget(6 * gib, DISPATCH_MEMORYPRESSURE_CRITICAL)).first);
static_assert(!idle(reported, 0, loaded_budget(6 * gib, 0)).first);
static_assert(!idle(reported, state + 1, reported).first);
constexpr auto grown = after_weights(reported);
static_assert(grown.first.context == 32768 && grown.first.quantized && grown.first.ubatch == 128);
static_assert(grown.second.checked_after_load && grown.second.context_tokens == grown.first.context);
static_assert(grown.second.system_bytes == 14206761984 && grown.second.metal_bytes == 13419878400);
static_assert(grown.second.context_system_limit_bytes == 416 * gib / 100 - 2 * gib);
static_assert(grown.second.context_metal_limit_bytes == 24 * gib - 12354813952);
static_assert(after_weights(loaded_budget(416 * gib / 100, warn)).first.context == 32768);
static_assert(after_weights(loaded_budget(416 * gib / 100, DISPATCH_MEMORYPRESSURE_CRITICAL)).first.context == 4096);
static_assert(after_weights(loaded_budget(416 * gib / 100, 0)).first.context == 4096);
static_assert(after_weights(loaded_budget(2 * gib)).first.context == 4096);
constexpr auto lost = after_weights(reported, retry_budget, loaded_budget(gib));
static_assert(lost.first.context == 4096 && lost.second.system_bytes == muse);
static_assert(lost.second.context_system_limit_bytes == 0);

// Bound the search on both the initial whole-load and the live budgets.
constexpr auto partial = after_weights(loaded_budget(2 * gib + muse_buffers(16384).context));
static_assert(partial.first.context == 16384 && partial.second.context_tokens == 16384);
static_assert(partial.second.system_bytes == 13726514176 && partial.second.metal_bytes == 12948019200);
// A live Qwen retry lost headroom while probing. Reproduce a drop using
// the Muse estimates, both at the first measurement and mid-search.
constexpr auto tighter = loaded_budget(2 * gib + muse_buffers(8192).context);
constexpr auto changed = after_weights(reported, retry_budget, tighter);
static_assert(changed.first.context == 8192 && changed.second.context_tokens == 8192);
static_assert(changed.second.context_system_limit_bytes == muse_buffers(8192).context);
constexpr auto mid_search = after_weights(loaded_budget(2 * gib + muse_buffers(16384).context),
                                         retry_budget, tighter, 3);
static_assert(mid_search.first.context == 8192 && mid_search.second.system_bytes == 13486390272);
static_assert(after_weights(loaded_budget(4 * gib, warn, 6 * gib + muse_buffers(8192).device_context))
                  .first.context == 8192);
static_assert(after_weights(reported, {muse + 2 * gib, 24 * gib, 24 * gib}).first.context == 4096);
static_assert(after_weights(reported, {19 * gib, device + 6 * gib, 24 * gib}).first.context == 4096);

// A real follow-up needed 4,704 tokens after 4,664. They both fit the
// same 4,864-token allocation. Do not exceed a model or caller limit.
static_assert(chat_capacity(ContextFit::pageable, 8192, 4664, 4864) == 4864);
static_assert(chat_capacity(ContextFit::pageable, 4700, 4664, 4864) == 4700);
static_assert(chat_capacity(ContextFit::pageable, 8192, 4664, 4608) == 4608);
static_assert(chat_capacity(ContextFit::fixed, 4664, 4664, 4864) == 4664);
static_assert(chat_capacity(ContextFit::adaptive, 8192, 4664, 4864) == 4664);
static_assert(chat_capacity(ContextFit::automatic, 8192, 4664, 4864) == 4664);
constexpr auto without_q8 = fit_chat_context(65536, 35001, false, ContextFit::pageable, false,
    [](ChatAllocation plan) { return !plan.quantized; });
static_assert(without_q8->context == 35001 && without_q8->ubatch == 128 && !without_q8->quantized);

constexpr auto select(uint32_t budget, bool force_q8 = false, bool supports_q8 = true,
                      bool adaptive = true, bool inkling = false) {
    const auto fit = adaptive ? ContextFit::adaptive : ContextFit::automatic;
    return fit_chat_context(32768, 4096, force_q8, fit, inkling, [=](ChatAllocation plan) {
        if (plan.quantized && !supports_q8) return false;
        const auto cache = plan.context * (plan.quantized ? 1 : 2);
        return cache + 8 * plan.ubatch <= budget;
    });
}

constexpr auto full = select(70000);
static_assert(full->context == 32768 && !full->quantized && full->ubatch == 512);
constexpr auto smaller_batch = select(67000);
static_assert(smaller_batch->context == 32768 && !smaller_batch->quantized && smaller_batch->ubatch == 128);
constexpr auto compact = select(40000);
static_assert(compact->context == 32768 && compact->quantized && compact->ubatch == 512);
constexpr auto reduced = select(22000);
static_assert(reduced->context == 20736 && reduced->quantized && reduced->ubatch == 128);
constexpr auto standard = select(22000, false, false);
static_assert(standard->context == 10240 && !standard->quantized);
static_assert(select(70000, true)->quantized);
static_assert(!select(70000, true, false));
static_assert(select(5120)->context == 4096 && !select(5119));

// A rejected benchmark allocation must not turn into a different benchmark.
constexpr bool exact(ContextFit fit, uint32_t batch, bool q8) {
    auto matches = [=](ChatAllocation plan) {
        return plan.context == 73728 && plan.ubatch == batch && plan.quantized == q8;
    };
    const auto selected = fit_chat_context(73728, 73728, q8, fit, false, [](ChatAllocation) { return true; });
    const auto fallback = fit_chat_context(73728, 73728, q8, fit, false,
        [&](ChatAllocation plan) { return !matches(plan); });
    return selected && matches(*selected) && !fallback;
}
static_assert(exact(ContextFit::exact_128, 128, false) && exact(ContextFit::exact_128, 128, true));
static_assert(exact(ContextFit::exact_512, 512, false) && exact(ContextFit::exact_512, 512, true));

// Existing fixed-cache hosts must not silently change cache precision.
constexpr auto legacy = select(40000, false, true, false);
static_assert(legacy->context == 17920 && !legacy->quantized && legacy->ubatch == 512);
constexpr auto loop = select(67000, false, true, false, true);
static_assert(loop->context == 32768 && !loop->quantized && loop->ubatch == 128);
constexpr auto small_model = fit_chat_context(1023, 1023, false, ContextFit::adaptive, false,
    [](ChatAllocation plan) { return plan.context == 1023; });
static_assert(small_model->context == 1023 && !small_model->quantized);
constexpr auto unaligned = fit_chat_context(4100, 4000, false, ContextFit::adaptive, false,
    [](ChatAllocation plan) { return plan.context <= 4096; });
static_assert(unaligned->context == 4096);

// The first sample can still include a model that has just been unloaded.
constexpr auto after_unload = fit_chat_context(65536, 35001, false, ContextFit::adaptive, false,
    [first = true](ChatAllocation) mutable {
        if (!first) return true;
        first = false;
        return false;
    });
static_assert(after_unload->context == 65536 && after_unload->ubatch == 512 && !after_unload->quantized);
}
