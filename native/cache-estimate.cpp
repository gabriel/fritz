#include "fit.h"
#include "ggml-backend.h"
#include <cstdlib>
#include <iostream>
#include <string_view>

int main(int argc, char ** argv) {
    if (argc != 4) return 1;
    const std::string_view mode = argv[3];
    if (mode != "standard" && mode != "8-bit") return 1;

    llama_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
    llama_backend_init();
    ggml_backend_load_all();
    auto gpu = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_GPU);
    if (!gpu) {
        std::cerr << "Metal is unavailable\n";
        return 1;
    }

    ggml_backend_dev_t devices[] = {gpu, nullptr};
    auto model = llama_model_default_params();
    model.devices = devices;
    model.n_gpu_layers = 999;

    auto context = llama_context_default_params();
    context.n_ctx = std::strtoul(argv[2], nullptr, 10);
    context.n_batch = context.n_ubatch = 512;
    context.n_seq_max = 1;
    if (!context.n_ctx) return 1;

    if (mode == "8-bit") {
        context.type_k = context.type_v = GGML_TYPE_Q8_0;
        context.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED;
    }

    try {
        size_t bytes = 0;
        for (const auto & row : common_fit_measure({argv[1]}, &model, &context, nullptr, nullptr, GGML_LOG_LEVEL_ERROR)) {
            bytes += row.context;
        }
        std::cout << bytes << '\n';
    } catch (const std::exception & error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
