#include "llama.h"
#include "llama-cpp.h"
#include "ggml-backend.h"
#include "gguf.h"
#include "chat.h"
#include "chat-fit.h"
#include "fit.h"
#include "sampling.h"
#include "json-schema-to-grammar.h"
#include "src/llama-arch.h"
#include "src/llama-ext.h"
#include "unicode.h"
#include <algorithm>
#include <atomic>
#include <cstring>
#include <mach/mach.h>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <sys/mman.h>
#include <sys/sysctl.h>

using json = common_json;
using Cancel = bool (*)(void *);
using Emit = bool (*)(void *, const char *);
using ReportLoadProgress = void (*)(float, void *);
static void require(bool value, const char * message) {
    if (!value) throw std::runtime_error(message);
}
static char * copy(const std::string & text) {
    auto * result = new char[text.size()+1];
    std::memcpy(result, text.c_str(), text.size()+1);
    return result;
}
struct Control {
    Cancel cancel;
    void * data;
    bool stopped() const { return cancel(data); }
    void check() const { require(!stopped(), "Local inference cancelled"); }
};
static bool check_load_cancelled(float, void * data) { return !static_cast<Control *>(data)->stopped(); }
struct LoadProgress {
    Control & control;
    ReportLoadProgress report;
    void * output;
    int percent = -1;
};
static bool report_load_progress(float fraction, void * data) {
    auto & load = *static_cast<LoadProgress *>(data);
    if (load.control.stopped()) return false;
    const int percent = static_cast<int>(fraction * 100);
    if (percent > load.percent) {
        load.percent = percent;
        load.report(fraction, load.output);
    }
    return true;
}
static bool abort_decode(void * data) { return static_cast<Control *>(data)->stopped(); }

struct Model {
    std::unique_ptr<llama_model, decltype(&llama_model_free)> weights{nullptr, llama_model_free};
    std::unique_ptr<llama_context, decltype(&llama_free)> context{nullptr, llama_free};
    llama_batch_ext_ptr batch;
    common_chat_templates_ptr templates;
    bool qwen4 = false;
    int capacity;
    // Only an exact continuation can request a state transfer on overflow.
    size_t grow_minimum = 0;
    // The live sequence includes decoded reply tokens. The checkpoint is a
    // shorter fallback for templates that rewrite the previous assistant cue.
    std::vector<llama_token> decoded;
    std::vector<llama_token> cached_prompt;
    std::vector<uint8_t> checkpoint;

    void invalidate_prompt() {
        decoded.clear();
        cached_prompt.clear();
    }

    // Reuse llama.cpp's batch storage on every decode, including single-token
    // steps. Sequence zero continues from the live or restored memory position.
    void decode(const llama_token * tokens, size_t count, Control & control, const int8_t * outputs = nullptr) {
        const size_t limit = llama_n_batch(context.get());
        llama_pos pos = llama_memory_seq_pos_max(llama_get_memory(context.get()), 0) + 1;
        for (size_t start = 0; start < count; start += limit) {
            control.check();
            const size_t end = std::min(start + limit, count);
            llama_batch_ext_clear(batch.get());
            for (size_t i = start; i < end; ++i, ++pos) {
                const auto idx = llama_batch_ext_add_token(batch.get(), 0, tokens[i]);
                const bool output = outputs ? outputs[i] != 0 : i + 1 == end;
                require(idx >= 0 && llama_batch_ext_set_pos(batch.get(), idx, &pos) &&
                        llama_batch_ext_set_output_logits(batch.get(), idx, output),
                        "llama.cpp could not prepare the local batch");
            }
            require(llama_process(context.get(), LLAMA_PROCESS_TYPE_DECODE, batch.get()) == 0,
                    "llama.cpp could not decode the local request");
            llama_synchronize(context.get());
        }
        control.check();
    }

    bool can_continue(const std::vector<llama_token> & tokens) const {
        return !decoded.empty() && decoded.size() < tokens.size() &&
               std::equal(decoded.begin(), decoded.end(), tokens.begin()) &&
               llama_memory_seq_pos_max(llama_get_memory(context.get()), 0) == static_cast<llama_pos>(decoded.size()) - 1;
    }

    size_t prefill_chat(std::vector<llama_token> & tokens, size_t checkpoint_at, Control & control) {
        const auto mem = llama_get_memory(context.get());
        constexpr auto flags = LLAMA_STATE_SEQ_FLAGS_PARTIAL_ONLY;
        size_t reused = 0;
        // Continue directly only if *every* token already processed, including
        // the reply, is an exact prefix. Always leave a suffix for fresh logits.
        if (decoded.size() <= checkpoint_at && can_continue(tokens)) {
            reused = decoded.size();
        } else if (checkpoint_at && !cached_prompt.empty() && cached_prompt.size() < tokens.size() &&
                   std::equal(cached_prompt.begin(), cached_prompt.end(), tokens.begin())) {
            const auto end = static_cast<llama_pos>(cached_prompt.size());
            // Restore recurrent and sliding-window state before trimming the attention suffix.
            if (llama_state_seq_set_data_ext(context.get(), checkpoint.data(), checkpoint.size(), 0, flags) == checkpoint.size() &&
                llama_memory_seq_rm(mem, 0, end, -1) && llama_memory_seq_pos_max(mem, 0) == end - 1) {
                reused = cached_prompt.size();
            }
        }
        decoded.clear();
        if (!reused) {
            cached_prompt.clear();
            llama_memory_clear(mem, true);
        }

        if (checkpoint_at > reused) {
            constexpr size_t checkpoint_limit = 256 * 1024 * 1024;
            decode(tokens.data()+reused, checkpoint_at-reused, control);
            const auto size = llama_state_seq_get_size_ext(context.get(), 0, flags);
            cached_prompt.clear();
            if (size && size <= checkpoint_limit) {
                checkpoint.resize(size);
                if (llama_state_seq_get_data_ext(context.get(), checkpoint.data(), size, 0, flags) == size) {
                    cached_prompt.assign(tokens.begin(), tokens.begin()+checkpoint_at);
                }
            }
            decode(tokens.data()+checkpoint_at, tokens.size()-checkpoint_at, control);
        } else {
            decode(tokens.data()+reused, tokens.size()-reused, control);
        }
        if (checkpoint_at) decoded = std::move(tokens);
        return reused;
    }
};
// Clear callbacks before their stack-owned control object leaves scope.
struct CallbackScope {
    Model & model;
    ~CallbackScope() { llama_set_abort_callback(model.context.get(), nullptr, nullptr); }
};

static ChatBudget chat_budget(ContextFit fit, ggml_backend_dev_t gpu) {
    size_t metal_available = 0, recommended = 0;
    ggml_backend_dev_memory(gpu, &metal_available, &recommended);
    if (fit == ContextFit::fixed) return {0, metal_available, recommended};
    vm_statistics64_data_t stats{};
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    auto host = mach_host_self();
    const auto status = host_statistics64(host, HOST_VM_INFO64, reinterpret_cast<host_info64_t>(&stats), &count);
    mach_port_deallocate(mach_task_self(), host);
    uint64_t physical = 0;
    size_t length = sizeof(physical);
    require(status == KERN_SUCCESS && sysctlbyname("hw.memsize", &physical, &length, nullptr, 0) == 0,
            "Could not measure available memory. Close other apps and try again.");

    // The ordinary fit, like the catalog, counts file cache and purgeable pages.
    const int64_t occupied_pages = int64_t(stats.internal_page_count) + stats.wire_count
                                  + stats.compressor_page_count - stats.purgeable_count;
    const uint64_t occupied = std::max<int64_t>(0, occupied_pages) * uint64_t(vm_kernel_page_size);
    const uint64_t immediate = physical - std::min(physical, occupied);
    const ChatBudget budget{immediate, metal_available, recommended};
    if (fit != ContextFit::pageable) return budget;

    int pressure = 0;
    length = sizeof(pressure);
    if (sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &length, nullptr, 0) != 0 ||
        length != sizeof(pressure)) return {0, metal_available, recommended};
    // Match Model Status. Speculative pages are already included in free_count.
    const uint64_t pages = uint64_t(stats.free_count) + stats.active_count + stats.inactive_count;
    const auto reclaimable = chat_reclaimable_pages(stats.free_count, stats.speculative_count,
                                                     stats.external_page_count, stats.purgeable_count);
    return budget.pageable(physical, pages * vm_kernel_page_size, reclaimable * vm_kernel_page_size, pressure);
}

static size_t qwen4_lazy_table_bytes(const char * path, ggml_backend_dev_t gpu) {
    if (!llama_supports_mmap()) return 0;
    ggml_backend_dev_props props{};
    ggml_backend_dev_get_props(gpu, &props);
    if (!props.caps.mmap_support) return 0;
    std::unique_ptr<gguf_context, decltype(&gguf_free)> metadata{
        gguf_init_from_file(path, {true, nullptr}), gguf_free
    };
    if (!metadata) return 0;
    // Unsloth puts the lazy lookup tensor alone in the second GGUF.
    // Only follow the numbered companion of a declared two-part model.
    const auto split = gguf_find_key(metadata.get(), "split.count");
    if (split >= 0 && gguf_get_kv_type(metadata.get(), split) == GGUF_TYPE_UINT16 &&
        gguf_get_val_u16(metadata.get(), split) == 2) {
        std::string prefix(std::strlen(path) + 1, '\0');
        std::string second(prefix.size(), '\0');
        if (!llama_split_prefix(prefix.data(), prefix.size(), path, 0, 2)) return 0;
        llama_split_path(second.data(), second.size(), prefix.c_str(), 1, 2);
        metadata.reset(gguf_init_from_file(second.c_str(), {true, nullptr}));
        if (!metadata) return 0;
    }
    const auto tensor = gguf_find_tensor(metadata.get(), "per_layer_token_embd.weight");
    const size_t bytes = tensor < 0 ? 0 : gguf_get_tensor_size(metadata.get(), tensor);
    // llama.cpp's default lazy mode maps this table on demand above 4 GiB.
    return bytes > (4ULL << 30) ? bytes : 0;
}

// llama.cpp's measurement temporarily installs a process-wide logger.
static std::mutex measure_lock;
static ChatBuffers measure_context(const char * path, const llama_model_params & model,
                                   const llama_context_params & context, size_t lazy_table_bytes) {
    const auto rows = common_fit_measure({path}, &model, &context, nullptr, nullptr, GGML_LOG_LEVEL_ERROR);
    ChatBuffers bytes{};
    for (const auto & row : rows) {
        const bool host = row.kind == common_memory_breakdown_row::HOST;
        bytes.weights += host ? row.model - std::min(row.model, lazy_table_bytes) : row.model;
        bytes.context += row.context + row.compute;
        if (!host) {
            bytes.device_weights += row.model;
            bytes.device_context += row.context + row.compute;
        }
    }
    return bytes;
}

extern "C" void fl_string_free(char * value) { delete[] value; }
extern "C" void fl_model_free(Model * model) { delete model; }
extern "C" bool fl_has_tool_template(const Model * model) {
    const char * source = llama_model_chat_template(model->weights.get(), nullptr);
    if (!source) return false;
    const std::string_view tmpl(source);
    // The pinned parser's analysis calls cannot satisfy Mistral's nine-character
    // ID check. Choose structured emulation before sending any tools or history.
    return tmpl.find("tools") != std::string_view::npos &&
           tmpl.find("tool_call.id|length != 9") == std::string_view::npos;
}

extern "C" char * fl_gguf_metadata(const char * path) {
    try {
        const std::unique_ptr<gguf_context, decltype(&gguf_free)> metadata{
            gguf_init_from_file(path, {true, nullptr}), gguf_free
        };
        require(bool(metadata), "The file could not be read as a GGUF model.");
        const auto arch_key = gguf_find_key(metadata.get(), "general.architecture");
        require(arch_key >= 0 && gguf_get_kv_type(metadata.get(), arch_key) == GGUF_TYPE_STRING,
                "The GGUF does not declare a model architecture.");
        const std::string arch = gguf_get_val_str(metadata.get(), arch_key);
        require(llm_arch_from_string(arch) != LLM_ARCH_UNKNOWN,
                "This GGUF architecture is unsupported. Choose a different chat model.");
        const auto template_key = gguf_find_key(metadata.get(), "tokenizer.chat_template");
        require(template_key >= 0 && gguf_get_kv_type(metadata.get(), template_key) == GGUF_TYPE_STRING
                && *gguf_get_val_str(metadata.get(), template_key),
                "Choose a GGUF chat or instruct model with a built-in chat template.");
        const auto context_key = gguf_find_key(metadata.get(), (arch + ".context_length").c_str());
        require(context_key >= 0 && gguf_get_kv_type(metadata.get(), context_key) == GGUF_TYPE_UINT32,
                "This GGUF does not declare its context window.");
        const uint32_t context = gguf_get_val_u32(metadata.get(), context_key);
        require(context > 0 && context <= INT32_MAX, "This GGUF declares an invalid context window.");
        return copy(json{{"architecture", arch}, {"context", context}}.dump());
    } catch (const std::exception & error) {
        return copy(json{{"error", error.what()}}.dump());
    }
}

// Keep in sync with ModelMemory in native.rs.
struct ModelMemory {
    uint64_t weight_bytes, context_bytes, compute_bytes, mapped_bytes;
    uint32_t context_tokens, batch_tokens, microbatch_tokens, allocated_tokens;
    bool quantized;
    FitEstimate fit;
    uint32_t previous_context_tokens;
    uint64_t previous_buffer_bytes;
};

static llama_context_params chat_config(ChatAllocation plan, Control & control) {
    auto config = llama_context_default_params();
    config.n_ctx = plan.context;
    config.n_batch = 512;
    config.n_ubatch = plan.ubatch;
    config.n_seq_max = 1;
    config.abort_callback = abort_decode;
    config.abort_callback_data = &control;
    if (plan.quantized) {
        config.type_k = config.type_v = GGML_TYPE_Q8_0;
        config.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED;
    }
    return config;
}

static void init_context(Model & model, llama_context_params config, Control & control,
                         ContextFit fit, uint32_t target, llama_model * resident = nullptr) {
    model.context.reset(llama_init_from_model(resident ? resident : model.weights.get(), config));
    control.check();
    require(bool(model.context), "llama.cpp could not allocate the local context. Close other models or reduce context size.");
    model.batch.reset(llama_batch_ext_init(model.context.get()));
    require(bool(model.batch), "llama.cpp could not allocate the local batch.");
    model.capacity = chat_capacity(fit, target, config.n_ctx, llama_n_ctx_seq(model.context.get()));
    llama_set_abort_callback(model.context.get(), nullptr, nullptr);
}

static ModelMemory model_memory(const Model & model, bool quantized, FitEstimate estimate) {
    // Snapshot the final allocation, after automatic fitting and any batch changes.
    // Context buffers include recurrent state on hybrid models.
    ModelMemory memory{};
    for (const auto & entry : llama_get_memory_breakdown(model.context.get())) {
        memory.weight_bytes += entry.second.model;
        memory.context_bytes += entry.second.context;
        memory.compute_bytes += entry.second.compute;
    }
    // Lazy tensors are already included in the mapped host weight buffers.
    memory.mapped_bytes = std::min<uint64_t>(memory.weight_bytes, llama_model_lazy_size(model.weights.get()));
    memory.weight_bytes -= memory.mapped_bytes;
    memory.context_tokens = model.capacity;
    memory.batch_tokens = llama_n_batch(model.context.get());
    memory.microbatch_tokens = llama_n_ubatch(model.context.get());
    memory.allocated_tokens = llama_n_ctx_seq(model.context.get());
    memory.quantized = quantized;
    memory.fit = estimate;
    return memory;
}

extern "C" Model * fl_model_load(const char * path, int context, int minimum_context, ContextFit fit, bool chat, bool inkling_loop,
                                 bool qwen4, bool quantize_kv_cache, bool allow_memory_overcommit, Cancel cancel, void * data,
                                 ReportLoadProgress report, void * output, ModelMemory * memory, LoadWarning * memory_warning, char ** error) {
    try {
        static std::once_flag initialized;
        std::call_once(initialized, [] {
            llama_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
            llama_backend_init();
            ggml_backend_load_all();
        });
        Control control{cancel,data};
        control.check();
        auto gpu = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_GPU);
        require(gpu, "Metal is unavailable for local inference");
        ggml_backend_dev_t devices[] = {gpu,nullptr};
        auto params = llama_model_default_params();
        params.devices = devices;
        params.n_gpu_layers = 999;
        // Keep the six non-repeating prelude layers' experts in CPU memory on
        // smaller Metal devices, leaving room for the loop's KV and compute buffers.
        const llama_model_tensor_buft_override inkling_overrides[] = {
            {R"(^blk\.[0-5]\.ffn_(gate_up|down)_exps\.weight$)", ggml_backend_cpu_buffer_type()},
            {nullptr, nullptr},
        };
        if (inkling_loop) {
            size_t metal_free, metal_total;
            ggml_backend_dev_memory(gpu, &metal_free, &metal_total);
            if (metal_free < 20ULL * 1024 * 1024 * 1024) {
                params.tensor_buft_overrides = inkling_overrides;
            }
        }
        params.progress_callback = check_load_cancelled;
        params.progress_callback_user_data = &control;
        ChatAllocation selected{static_cast<uint32_t>(context), 512, quantize_kv_cache};
        ChatBuffers base{};
        const size_t lazy_table_bytes = minimum_context > 0 && qwen4 ? qwen4_lazy_table_bytes(path, gpu) : 0;
        if (minimum_context > 0) {
            const std::lock_guard<std::mutex> lock(measure_lock);
            const auto minimum = static_cast<uint32_t>(minimum_context);
            // An exact window is also the minimum. Keep the same pressure,
            // host and Metal checks as the minimum-window retry.
            const auto budget = exact_microbatch(fit) ? ContextFit::pageable : fit;
            auto fits = [&](ChatAllocation candidate) {
                control.check();
                try {
                    const auto bytes = measure_context(path, params, chat_config(candidate, control), lazy_table_bytes);
                    if (fit == ContextFit::pageable) base = bytes;
                    return chat_budget(budget, gpu).probe(budget, candidate, bytes.weights + bytes.context,
                        bytes.device_weights + bytes.device_context, 0,
                        budget == ContextFit::pageable ? memory_warning : nullptr, memory->fit);
                } catch (const std::runtime_error & error) {
                    control.check();
                    if (exact_microbatch(fit)) throw;
                    if (std::strcmp(error.what(), "failed to create llama_context from model") != 0) throw;
                    // Optional Q8 and larger microbatches can be unsupported.
                    if (candidate.context == minimum && candidate.quantized == quantize_kv_cache &&
                        (candidate.ubatch == 128 || (!inkling_loop && fit != ContextFit::adaptive))) {
                        if (quantize_kv_cache) {
                            throw std::runtime_error("llama.cpp could not initialize the 8-bit KV cache. Turn off 8-bit Chat KV Cache in Local Models or choose a smaller Context Budget.");
                        }
                        if (fit != ContextFit::fixed) throw;
                    }
                    return false;
                }
            };
            auto choice = fit_chat_context(selected.context, minimum, quantize_kv_cache,
                                           fit, inkling_loop, fits);
            control.check();
            memory->fit.minimum_context_tokens = minimum;
            memory->fit.target_context_tokens = selected.context;
            if (choice) {
                selected = *choice;
            } else {
                require(fit != ContextFit::fixed, minimum > 4096
                    ? "The local context does not fit available Metal memory. Choose a smaller Context Budget, a smaller model, or close other models."
                    : "The model and its minimum context do not fit available Metal memory. Close other models or choose a smaller model.");
                selected = {minimum, inkling_loop ? 128u : 512u, quantize_kv_cache};
                if (!allow_memory_overcommit || fit != ContextFit::automatic) {
                    if (memory_warning->reason == LoadWarning::none) memory_warning->reason = LoadWarning::over_budget;
                    if (fit == ContextFit::automatic && !quantize_kv_cache) {
                        selected.quantized = true;
                        if (fits(selected)) memory_warning->reason = LoadWarning::try_q8;
                    }
                    control.check();
                    return nullptr;
                }
            }
        }
        auto result = std::make_unique<Model>();
        LoadProgress load{control, report, output};
        auto load_params = params;
        load_params.progress_callback = report_load_progress;
        load_params.progress_callback_user_data = &load;
        result->weights.reset(llama_model_load_from_file(path, load_params));
        control.check();
        require(bool(result->weights), "llama.cpp could not load the local GGUF. Check model integrity and available memory.");
        const auto admitted = selected;
        const auto preflight = memory->fit;
        if (fit == ContextFit::pageable && selected.context < memory->fit.target_context_tokens) {
            const std::lock_guard<std::mutex> lock(measure_lock);
            auto estimate = preflight;
            try {
                selected = fit_loaded_context(selected, base, estimate,
                    [&] {
                        const auto budget = chat_budget(fit, gpu);
                        if (!budget.system_available) memory_warning->reason = LoadWarning::pressure;
                        return budget;
                    },
                    [&](ChatAllocation plan) {
                        control.check();
                        return measure_context(path, params, chat_config(plan, control), lazy_table_bytes);
                    });
                memory->fit = estimate;
            } catch (const std::runtime_error &) {
                // A larger optional context can be unsupported. Keep the preflight
                // allocation and estimate together. Cancellation still propagates.
            }
            control.check();
            if (memory_warning->reason == LoadWarning::pressure) return nullptr;
        }
        auto config = chat_config(selected, control);
#ifdef FRITZ_DECISION
        if (!chat && llama_model_meta_val_str(result->weights.get(), "pplx_decider.protocol_version", nullptr, 0) > 0) {
            // Decider Flash uses noncausal attention, so its prompt must fit in one microbatch.
            config.n_batch = config.n_ubatch = config.n_ctx;
        }
#endif
        try {
            init_context(*result, config, control, fit, context);
        } catch (const std::runtime_error &) {
            control.check();
            if (selected.context == admitted.context) throw;
            // An estimate isn't an allocation guarantee. Release any partial
            // context and retry the admitted window once with the same weights.
            result->batch.reset();
            result->context.reset();
            selected = admitted;
            memory->fit = preflight;
            const auto budget = chat_budget(fit, gpu);
            if (!budget.system_available) {
                memory_warning->reason = LoadWarning::pressure;
                return nullptr;
            }
            budget.probe_loaded(selected, base, memory->fit);
            init_context(*result, chat_config(selected, control), control, fit, context);
        }
        if (chat) {
            const auto * tmpl = llama_model_chat_template(result->weights.get(), nullptr);
            require(tmpl && *tmpl, "The local GGUF has no chat template");
            result->templates = common_chat_templates_init(result->weights.get(), "");
            result->qwen4 = qwen4;
        }
        *memory = model_memory(*result, selected.quantized, memory->fit);
        if (exact_microbatch(fit)) {
            require(memory->context_tokens == selected.context && memory->batch_tokens == 512 &&
                    memory->microbatch_tokens == selected.ubatch,
                    "llama.cpp could not honor the requested context and microbatch.");
        }
        return result.release();
    } catch (const std::exception & e) {
        *error = copy(e.what());
        return nullptr;
    }
}
#ifdef FRITZ_DECISION
extern "C" char * fl_tokenize(Model * model, const char * text, bool special) {
    try {
        return copy(json({{"tokens",common_tokenize(llama_model_get_vocab(model->weights.get()),text,special,true)}}).dump());
    } catch (const std::exception & e) { return copy(json({{"error",e.what()}}).dump()); }
}
extern "C" char * fl_logits(Model * model, const unsigned * ids, size_t n, unsigned first,
                            size_t count, Cancel cancel, void * data) {
    try {
        require(n>0 && n<=size_t(model->capacity), "Bosun prompt exceeds its context limit");
        const int vocab = llama_vocab_n_tokens(llama_model_get_vocab(model->weights.get()));
        require(vocab == 151925, "Bosun vocabulary differs from the pinned contract");
        require(first<=unsigned(vocab) && count<=size_t(vocab-first), "Bosun decision slots exceed the model vocabulary");
        Control control{cancel,data};
        llama_set_abort_callback(model->context.get(), abort_decode, &control);
        CallbackScope scope{*model};
        model->invalidate_prompt();
        llama_memory_clear(llama_get_memory(model->context.get()), true);
        std::vector<llama_token> tokens(ids,ids+n);
        model->decode(tokens.data(),tokens.size(),control);
        const float * scores = llama_get_logits_ith(model->context.get(),-1);
        require(scores, "Bosun returned no final-position logits");
        std::vector<float> result(scores+first,scores+first+count);
        return copy(json({{"logits",result}}).dump());
    } catch (const std::exception & e) { return copy(json({{"error",e.what()}}).dump()); }
}
extern "C" char * fl_pplx_metadata(const char * path) {
    try {
        const std::unique_ptr<gguf_context, decltype(&gguf_free)> metadata{
            gguf_init_from_file(path, {true, nullptr}), gguf_free
        };
        require(bool(metadata), "Could not read the Decider Flash GGUF.");
        const auto field = [&](const char * key, gguf_type type) {
            const auto index = gguf_find_key(metadata.get(), key);
            require(index >= 0 && gguf_get_kv_type(metadata.get(), index) == type,
                    "The Decider Flash GGUF is missing protocol metadata.");
            return index;
        };
        const auto strings = [&](const char * key) {
            const auto index = field(key, GGUF_TYPE_ARRAY);
            require(gguf_get_arr_type(metadata.get(), index) == GGUF_TYPE_STRING,
                    "The Decider Flash GGUF has invalid protocol strings.");
            std::vector<std::string> values;
            for (size_t i = 0; i < gguf_get_arr_n(metadata.get(), index); ++i) {
                values.emplace_back(gguf_get_arr_str(metadata.get(), index, i));
            }
            return values;
        };
        const auto ids = field("pplx_decider.token_ids", GGUF_TYPE_ARRAY);
        require(gguf_get_arr_type(metadata.get(), ids) == GGUF_TYPE_INT32,
                "The Decider Flash GGUF has invalid option token IDs.");
        const auto * tokens = static_cast<const int32_t *>(gguf_get_arr_data(metadata.get(), ids));
        return copy(json{
            {"version", gguf_get_val_u32(metadata.get(), field("pplx_decider.protocol_version", GGUF_TYPE_UINT32))},
            {"template", gguf_get_val_str(metadata.get(), field("pplx_decider.template", GGUF_TYPE_STRING))},
            {"marker", gguf_get_val_str(metadata.get(), field("pplx_decider.marker", GGUF_TYPE_STRING))},
            {"temperature", gguf_get_val_f64(metadata.get(), field("pplx_decider.temperature", GGUF_TYPE_FLOAT64))},
            {"codes", strings("pplx_decider.codes")},
            {"escape_tokens", strings("pplx_decider.escape_tokens")},
            {"token_ids", std::vector<int32_t>(tokens, tokens + gguf_get_arr_n(metadata.get(), ids))},
        }.dump());
    } catch (const std::exception & e) { return copy(json({{"error",e.what()}}).dump()); }
}

extern "C" char * fl_decision_readouts(Model * model, const uint32_t * ids, size_t n, uint32_t marker,
                                       const uint32_t * labels, size_t count, Cancel cancel, void * data) {
    try {
        const auto * vocab = llama_model_get_vocab(model->weights.get());
        const auto vocab_size = uint32_t(llama_vocab_n_tokens(vocab));
        auto in_vocab = [vocab_size](uint32_t id) { return id < vocab_size; };
        require(n > 0 && n <= llama_n_ubatch(model->context.get()) && !llama_get_causal_attn(model->context.get()),
                "Decision scoring requires a noncausal prompt that fits in one microbatch.");
        require(count > 0 && std::all_of(labels, labels + count, in_vocab), "Invalid decision option token IDs.");
        std::vector<llama_token> tokens(ids, ids + n);
        std::vector<int8_t> outputs(n);
        std::vector<int32_t> markers;
        for (size_t i = 0; i < n; ++i) {
            if (ids[i] == marker) {
                markers.push_back(static_cast<int32_t>(i));
                outputs[i] = 1;
            }
        }
        require(!markers.empty() && markers.size() <= 64, "Invalid decision readout positions.");
        Control control{cancel, data};
        control.check();
        llama_set_abort_callback(model->context.get(), abort_decode, &control);
        CallbackScope scope{*model};
        model->invalidate_prompt();
        llama_memory_clear(llama_get_memory(model->context.get()), true);
        model->decode(tokens.data(), tokens.size(), control, outputs.data());
        std::vector<std::vector<float>> rows;
        for (int32_t position : markers) {
            const float * scores = llama_get_logits_ith(model->context.get(), position);
            require(scores, "llama.cpp omitted a decision readout.");
            auto & row = rows.emplace_back();
            for (size_t i = 0; i < count; ++i) row.push_back(scores[labels[i]]);
        }
        return copy(json({{"logits",rows}}).dump());
    } catch (const std::exception & e) { return copy(json({{"error",e.what()}}).dump()); }
}
#endif

// Rust gives this operation sole ownership. An idle request supplies its own
// minimum. Overflow growth requires the exact-prefix proof from fl_chat.
// False tells Rust to drop the handle. An optional miss keeps it unchanged.
extern "C" bool fl_resize_chat(Model * model, const char * path, uint32_t target, uint32_t idle_minimum,
                                Cancel cancel, void * data, ModelMemory * memory) {
    const bool idle = idle_minimum != 0;
    bool keep_on_failure = idle;
    try {
        Control control{cancel, data};
        control.check();
        const auto minimum = idle ? idle_minimum : model->grow_minimum;
        model->grow_minimum = 0;
        const auto previous = memory->context_tokens;
        const bool shrink = target < previous;
        if (!minimum || minimum > target || target == previous || (!idle && shrink) ||
            (shrink && target < model->decoded.size()) || (idle && !shrink && minimum <= previous) ||
            int64_t(target) > llama_model_n_ctx_train(model->weights.get())) return idle;
        const bool transfer = !shrink && !model->decoded.empty();
        const auto size = transfer ? llama_state_seq_get_size(model->context.get(), 0) : 0;
        if ((transfer && !size) || (!idle && !transfer)) return idle;
        auto gpu = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_GPU);
        if (!gpu) return idle;

        ChatAllocation plan{target, 128, memory->quantized};
        FitEstimate estimate{};
        auto current = [&] { return chat_budget(ContextFit::pageable, gpu); };
        {
            auto params = llama_model_default_params();
            ggml_backend_dev_t devices[] = {gpu, nullptr};
            params.devices = devices;
            params.n_gpu_layers = 999;
            params.progress_callback = check_load_cancelled;
            params.progress_callback_user_data = &control;
            const std::lock_guard<std::mutex> lock(measure_lock);
            auto measure = [&](ChatAllocation candidate) {
                control.check();
                return measure_context(path, params, chat_config(candidate, control), 0);
            };
            if (shrink) {
                // Release first, so returning memory never requires a second
                // live cache or a potentially large copy of the sequence.
                if (measure(plan).context >= memory->context_bytes + memory->compute_bytes ||
                    !current().system_available) return true;
            } else if (idle) {
                const auto choice = fit_idle_growth(idle_minimum, target, memory->quantized,
                                                    size, estimate, current, measure);
                if (!choice) return true;
                plan = *choice;
            } else {
                const auto bytes = measure(plan);
                // The resident weights and old context already count against both budgets.
                if (!chat_budget(ContextFit::adaptive, gpu).probe(ContextFit::adaptive, plan, bytes.context,
                        bytes.device_context, size, nullptr, estimate)) return false;
                estimate.minimum_context_tokens = minimum;
                estimate.target_context_tokens = target;
            }
        }
        control.check();
        auto release = [size](uint8_t * p) { munmap(p, size); };
        std::unique_ptr<uint8_t, decltype(release)> state{nullptr, release};
        if (transfer) {
            auto * buffer = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
            if (buffer == MAP_FAILED) return idle;
            state.reset(static_cast<uint8_t *>(buffer));
            if (llama_state_seq_get_data(model->context.get(), state.get(), size, 0) != size) return idle;
        }
        control.check();
        if (shrink || !idle) {
            keep_on_failure = false;
            std::vector<uint8_t>().swap(model->checkpoint);
            model->cached_prompt.clear();
            model->batch.reset();
            model->context.reset();
        } else {
            // Optional growth never sacrifices a working window. Account for
            // both contexts and recheck pressure after copying the live state.
            // The temporary state is now in use and already reflected in free pages.
            if (!current().idle_growth(0).fits(ContextFit::adaptive, estimate.system_bytes,
                                                estimate.metal_bytes)) return true;
        }

        Model next{};
        init_context(next, chat_config(plan, control), control, ContextFit::adaptive, plan.context, model->weights.get());
        if (next.capacity < int64_t(plan.context)) return keep_on_failure;
        if (transfer) {
            if (llama_state_seq_set_data(next.context.get(), state.get(), size, 0) != size ||
                llama_memory_seq_pos_max(llama_get_memory(next.context.get()), 0) !=
                    static_cast<llama_pos>(model->decoded.size()) - 1) return keep_on_failure;
            state.reset();
        }
        control.check();
        if (idle && !shrink && !current().normal_pressure) return true;
        keep_on_failure = false;
        model->batch.swap(next.batch);
        model->context.swap(next.context);
        model->capacity = next.capacity;
        // Idle growth copied the whole live sequence. Keep its shorter
        // checkpoint too, for templates that rewrite the assistant cue.
        // prefill_chat still checks the prefix and restored position.
        if (!transfer) {
            model->invalidate_prompt();
            std::vector<uint8_t>().swap(model->checkpoint);
        }
        auto updated = model_memory(*model, memory->quantized, estimate);
        if (idle) {
            updated.previous_context_tokens = previous;
            updated.previous_buffer_bytes = memory->weight_bytes + memory->context_bytes + memory->compute_bytes;
        }
        *memory = updated;
        return true;
    } catch (const std::exception &) {
        return keep_on_failure;
    }
}

extern "C" char * fl_chat(Model * model, const char * input, Cancel cancel, void * cancel_data,
                          Emit emit, void * emit_data) {
    try {
        Control control{cancel,cancel_data};
        llama_set_abort_callback(model->context.get(), abort_decode, &control);
        CallbackScope scope{*model};
        model->grow_minimum = 0;
        const auto request = json::parse(input);
        common_chat_templates_inputs inputs;
        inputs.messages = common_chat_msgs_parse_oaicompat(request.at("messages"));
        inputs.enable_thinking = !request.value("disable_thinking",false);
        for (const auto * key : {"reasoning_effort", "reasoning_strength"}) {
            if (request.contains(key)) inputs.chat_template_kwargs[key] = request.at(key).dump();
        }
        inputs.reasoning_format = COMMON_REASONING_FORMAT_DEEPSEEK;
        inputs.parallel_tool_calls = true;
        if (request.contains("tools")) inputs.tools = common_chat_tools_parse_oaicompat(request["tools"]);
        if (request.value("json_format",false)) inputs.json_schema = "{}";
        if (request.contains("response_schema")) {
            require(inputs.tools.empty(), "Cannot mix native tools with a structured reply");
            require(!inputs.enable_thinking, "Structured replies require thinking off");
        }
        const auto * vocab = llama_model_get_vocab(model->weights.get());
        common_chat_session session(model->templates.get(),vocab,inputs);
        const auto prompt = session.prompt().str();
        auto tokens = common_tokenize(model->context.get(), prompt, true, true);
        const auto prompt_tokens = tokens.size();
        const int limit = request.at("limit").get<int>();
        require(limit>0 && limit<=32768, "Invalid local output limit");
        const auto capacity = std::min(size_t(model->capacity), request.value("context_limit", size_t(model->capacity)));
        require(prompt_tokens > 0, "The local chat template produced an empty prompt.");
        // Report the exact requirement before touching live memory or emitting
        // text. A host can now refit once without guessing from byte counts.
        const auto required = prompt_tokens + size_t(limit);
        if (required > capacity) {
            if (required > size_t(model->capacity) && request.value("reuse_prompt", false) && model->can_continue(tokens)) {
                model->grow_minimum = required;
            }
            return copy(json{{"error", "context_overflow"}, {"required_tokens", required}}.dump());
        }
        common_params_sampling sampling;
        sampling.temp = 0;
        if (model->qwen4) {
            // Qwen 4's published sampling defaults differ between chat modes.
            sampling.temp = inputs.enable_thinking ? 1.0f : 0.7f;
            sampling.top_p = inputs.enable_thinking ? 0.95f : 0.8f;
            sampling.top_k = 20;
            sampling.min_p = 0.0f;
            sampling.penalty_present = inputs.enable_thinking ? 0.0f : 1.5f;
        }
        session.apply_sampling(sampling);
        if (request.contains("response_schema")) {
            // Emulation constrains just the generated JSON. Feeding the template's
            // assistant cue into that grammar can fail before the first token.
            sampling.grammar = {COMMON_GRAMMAR_TYPE_USER, json_schema_to_grammar(request.at("response_schema"))};
            sampling.grammar_lazy = false;
        }
        auto sampler = std::unique_ptr<common_sampler,decltype(&common_sampler_free)>(
            common_sampler_init(model->weights.get(),sampling), common_sampler_free);
        require(bool(sampler), "Could not initialize local sampling");
        size_t checkpoint_at = 0;
        if (request.value("reuse_prompt",false)) {
            // Some templates append a generation cue that changes when
            // the prompt is replayed as conversation history.
            checkpoint_at = tokens.size();
            const auto & cue = session.generation_prompt();
            if (!cue.empty() && cue.size() <= prompt.size() &&
                prompt.compare(prompt.size()-cue.size(), cue.size(), cue) == 0) {
                const auto prefix = common_tokenize(model->context.get(),
                    prompt.substr(0, prompt.size()-cue.size()), true, true);
                const auto same = std::mismatch(tokens.begin(), tokens.end(), prefix.begin(), prefix.end());
                checkpoint_at = std::min(checkpoint_at, size_t(same.first-tokens.begin()));
            }
        }
        const size_t reused = model->prefill_chat(tokens, checkpoint_at, control);
        common_chat_input pending;
        std::string sent;
        auto publish = [&](const common_chat_msg & message) {
            require(message.content.compare(0,sent.size(),sent)==0,
                    "The local chat parser revised already streamed content");
            if (message.content.size()>sent.size()) {
                auto delta = json({{"type","delta"},{"text",message.content.substr(sent.size())}}).dump();
                require(emit(emit_data,delta.c_str()), "Local inference cancelled");
                sent = message.content;
            }
        };
        bool complete = false;
        int generated = 0;
        for (; generated<limit;) {
            control.check();
            auto token = common_sampler_sample(sampler.get(),model->context.get(),-1);
            common_sampler_accept(sampler.get(),token,true);
            if (llama_vocab_is_eog(vocab,token)) { complete=true; break; }
            ++generated;
            pending.append(common_token_to_piece(model->context.get(),token,true),token);
            size_t safe = pending.text.size();
            for (const auto & stop : session.additional_stops()) {
                auto found = pending.text.find(stop);
                if (found!=std::string::npos) { safe=std::min(safe,found); complete=true; }
                if (!complete) {
                    for (size_t n=1;n<stop.size() && n<=pending.text.size();++n) {
                        if (pending.text.compare(pending.text.size()-n,n,stop,0,n)==0)
                            safe=std::min(safe,pending.text.size()-n);
                    }
                }
            }
            // Hold incomplete UTF-8 and possible stop delimiters across tokens.
            size_t valid=0;
            while (valid<safe) {
                auto cp=common_parse_utf8_codepoint(std::string_view(pending.text).substr(0,safe),valid);
                require(cp.status!=utf8_parse_result::INVALID,"Local model produced invalid UTF-8");
                if (cp.status==utf8_parse_result::INCOMPLETE) break;
                valid+=cp.bytes_consumed;
            }
            if (valid) {
                publish(session.feed(pending.substr(0,valid)));
                pending=pending.substr(valid);
            }
            if (complete) { pending={}; break; }
            if (generated<limit) {
                model->decode(&token,1,control);
                if (checkpoint_at) model->decoded.push_back(token);
            }
        }
        auto final = complete ? session.finish(pending) : session.msg();
        // Length-limited output is never promoted into an executable tool call.
        if (complete) publish(final);
        auto result=final.to_json_oaicompat();
        if (!complete) result.erase("tool_calls");
        control.check();
        if (!complete) model->invalidate_prompt();
        result["input_tokens"]=prompt_tokens;
        result["cached_input_tokens"]=reused;
        result["output_tokens"]=generated;
        result["truncated"]=!complete;
        return copy(result.dump());
    } catch (const std::exception & e) {
        model->invalidate_prompt();
        return copy(json({{"error",e.what()}}).dump());
    }
}
