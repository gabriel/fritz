// Exercise the production search with fixed budgets, without putting the test
// host under memory pressure. Compile with -fsyntax-only in the runtime suite.
#include "../native/chat-fit.h"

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

// Muse Glimmer 1.5 UD-IQ3_XXS, measured at 4096 tokens and a 128-token
// microbatch. A 32 GiB Mac can show 61% available with only 11 GiB immediate.
constexpr uint64_t muse = 13366328320ULL;
constexpr uint64_t device = 12594124800ULL;
constexpr auto available = pageable_chat_available(32 * gib, 11 * gib, 39 * gib / 2, DISPATCH_MEMORYPRESSURE_NORMAL);
static_assert(available == 19 * gib);
static_assert(!ChatBudget{11 * gib, 24 * gib, 24 * gib}.fits(ContextFit::adaptive, muse, device));
static_assert(ChatBudget{available, 24 * gib, 24 * gib}.fits(ContextFit::pageable, muse, device));
static_assert(!ChatBudget{available, 17 * gib, 24 * gib}.fits(ContextFit::pageable, muse, device));
static_assert(!ChatBudget{muse + 2 * gib - 1, 24 * gib, 24 * gib}.fits(ContextFit::pageable, muse, device));
static_assert(pageable_chat_available(32 * gib, 11 * gib, 14 * gib, DISPATCH_MEMORYPRESSURE_WARN) == 14 * gib);
static_assert(pageable_chat_available(32 * gib, 11 * gib, 19 * gib, DISPATCH_MEMORYPRESSURE_CRITICAL) == 0);
static_assert(pageable_chat_available(32 * gib, 11 * gib, 19 * gib, 0) == 0);

constexpr auto retry = fit_chat_context(32768, 4096, false, ContextFit::pageable, false,
    [](ChatAllocation) { return true; });
static_assert(retry->context == 4096 && retry->ubatch == 128 && retry->quantized);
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
