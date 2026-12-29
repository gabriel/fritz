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
static_assert(!laptop.pageable(24 * gib, 18 * gib, q4_device - 1, normal).fits(ContextFit::pageable, q4, q4_device));
static_assert(!laptop.pageable(24 * gib, q4 + 2 * gib - 1, 15 * gib, normal).fits(ContextFit::pageable, q4, q4_device));
static_assert(laptop.pageable(24 * gib, 18 * gib, 0, warn).fits(ContextFit::pageable, muse, device));

// Include existing device allocations. The higher ceiling still leaves 15%
// of the recommendation or 2 GiB, whichever is greater.
constexpr auto busy = ChatBudget{20 * gib, 19 * gib, 20 * gib}.pageable(32 * gib, 22 * gib, 19 * gib, normal);
static_assert(busy.fits(ContextFit::pageable, 17 * gib, 16 * gib));
static_assert(!busy.fits(ContextFit::pageable, 17 * gib, 16 * gib + 1));
constexpr auto small = ChatBudget{13 * gib, 12 * gib, 12 * gib}.pageable(16 * gib, 13 * gib, 11 * gib, normal);
static_assert(small.fits(ContextFit::pageable, 11 * gib, 10 * gib));
static_assert(!small.fits(ContextFit::pageable, 11 * gib, 10 * gib + 1));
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
