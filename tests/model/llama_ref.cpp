// Reference evaluation driver for parity verification against pinned llama.cpp-azookey.
// Built and run strictly under .raven/tools/ by scripts/parity.py; never linked into konbu.
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>

#include "llama.h"

static int run_eval(llama_model * model, const char * prompts_path, const char * out_path) {
    const llama_vocab * vocab = llama_model_get_vocab(model);
    const int32_t n_vocab = llama_vocab_n_tokens(vocab);

    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx = 256;
    cparams.n_batch = 256;
    cparams.n_ubatch = 256;
    cparams.n_threads = 4;
    cparams.n_threads_batch = 4;
    cparams.flash_attn = false;
    cparams.type_k = GGML_TYPE_F32;
    cparams.type_v = GGML_TYPE_F32;

    llama_context * ctx = llama_init_from_model(model, cparams);
    if (!ctx) {
        std::fprintf(stderr, "llama_init_from_model failed\n");
        return 1;
    }

    std::ifstream in(prompts_path);
    if (!in) {
        std::fprintf(stderr, "cannot open %s\n", prompts_path);
        llama_free(ctx);
        return 1;
    }
    std::FILE * out = std::fopen(out_path, "wb");
    if (!out) {
        std::fprintf(stderr, "cannot create %s\n", out_path);
        llama_free(ctx);
        return 1;
    }

    std::string line;
    std::vector<llama_token> toks(256);
    int count = 0;
    while (std::getline(in, line)) {
        if (!line.empty() && line.back() == '\r') {
            line.pop_back();
        }
        if (line.empty()) {
            continue;
        }
        int32_t n = llama_tokenize(vocab, line.c_str(), (int32_t)line.size(), toks.data(), (int32_t)toks.size(), false, false);
        if (n <= 0 || n > 256) {
            std::fprintf(stderr, "llama_tokenize failed on prompt %d (n=%d)\n", count, n);
            std::fclose(out);
            llama_free(ctx);
            return 1;
        }

        llama_kv_cache_clear(ctx);
        llama_batch batch = llama_batch_init(n, 0, 1);
        for (int32_t i = 0; i < n; ++i) {
            batch.token[i] = toks[i];
            batch.pos[i] = i;
            batch.n_seq_id[i] = 1;
            batch.seq_id[i][0] = 0;
            batch.logits[i] = (i == n - 1) ? 1 : 0;
        }
        batch.n_tokens = n;

        int rc = llama_decode(ctx, batch);
        llama_batch_free(batch);
        if (rc != 0) {
            std::fprintf(stderr, "llama_decode failed on prompt %d (rc=%d)\n", count, rc);
            std::fclose(out);
            llama_free(ctx);
            return 1;
        }

        const float * logits = llama_get_logits_ith(ctx, n - 1);
        if (!logits) {
            std::fprintf(stderr, "llama_get_logits_ith null on prompt %d\n", count);
            std::fclose(out);
            llama_free(ctx);
            return 1;
        }

        uint32_t argmax_id = 0;
        float best = logits[0];
        for (int32_t v = 1; v < n_vocab; ++v) {
            if (logits[v] > best) {
                best = logits[v];
                argmax_id = (uint32_t)v;
            }
        }

        uint32_t hdr[2] = {(uint32_t)n, argmax_id};
        std::fwrite(hdr, sizeof(uint32_t), 2, out);
        std::fwrite(toks.data(), sizeof(uint32_t), (size_t)n, out);
        std::fwrite(logits, sizeof(float), (size_t)n_vocab, out);
        count++;
    }

    std::fclose(out);
    llama_free(ctx);
    std::printf("Reference evaluated %d prompts -> %s\n", count, out_path);
    return 0;
}

static int run_tokenize(llama_model * model, const char * in_path, const char * out_path) {
    const llama_vocab * vocab = llama_model_get_vocab(model);
    std::ifstream in(in_path);
    std::ofstream out(out_path);
    if (!in || !out) {
        std::fprintf(stderr, "cannot open tokenize io files\n");
        return 1;
    }
    std::string line;
    std::vector<llama_token> toks(1024);
    while (std::getline(in, line)) {
        if (!line.empty() && line.back() == '\r') {
            line.pop_back();
        }
        int32_t n = llama_tokenize(vocab, line.c_str(), (int32_t)line.size(), toks.data(), (int32_t)toks.size(), false, false);
        if (n < 0) {
            std::fprintf(stderr, "tokenize failed (n=%d)\n", n);
            return 1;
        }
        for (int32_t i = 0; i < n; ++i) {
            if (i > 0) out << ' ';
            out << toks[i];
        }
        out << '\n';
    }
    return 0;
}

int main(int argc, char ** argv) {
    if (argc != 5) {
        std::fprintf(stderr, "usage: llama_ref <eval|tokenize> <model.gguf> <in> <out>\n");
        return 2;
    }
    llama_log_set([](enum ggml_log_level, const char *, void *) {}, nullptr);
    llama_backend_init();

    llama_model_params mparams = llama_model_default_params();
    mparams.n_gpu_layers = 0;
    llama_model * model = llama_model_load_from_file(argv[2], mparams);
    if (!model) {
        std::fprintf(stderr, "failed loading %s\n", argv[2]);
        llama_backend_free();
        return 1;
    }

    int rc = 2;
    if (std::strcmp(argv[1], "eval") == 0) {
        rc = run_eval(model, argv[3], argv[4]);
    } else if (std::strcmp(argv[1], "tokenize") == 0) {
        rc = run_tokenize(model, argv[3], argv[4]);
    }

    llama_model_free(model);
    llama_backend_free();
    return rc;
}
