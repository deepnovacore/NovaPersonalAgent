// JNI side of the Android on-device LLM (LlamaNative.kt): llama.cpp with pictures through mtmd.
//
// One Engine holds one model, its vision projector and one context. It is used from one thread at a time (the
// Kotlin engine thread); only `cancel` is called from other threads. Between turns the engine keeps
// - a checkpoint of the conversation's state at the end of the last prompt's history (the turns before the reply),
//   restored when the next prompt starts with that history. Qwen3.5-family models carry recurrent state that cannot
//   be rolled back to an earlier position, so a checkpoint is the only way to reuse a conversation;
// - the encoded pictures of recent turns, so a picture is read once per conversation, not on every turn.
#include <jni.h>
#include <android/log.h>

#include <dlfcn.h>
#include <malloc.h>

#include <algorithm>
#include <atomic>
#include <cstdlib>
#include <list>
#include <memory>
#include <random>
#include <stdexcept>
#include <string>
#include <vector>

#include "chat.h"
#include "ggml-backend.h"
#include "gguf.h"
#include "llama.h"
#include "mtmd-helper.h"
#include "mtmd.h"

namespace {

constexpr const char * kTag = "NovaLlm";
constexpr int kBatch = 512;
constexpr size_t kKeptPictures = 4;

/// Thrown with one of the contract's error codes; reaches Kotlin as a LlamaException.
struct EngineError : std::runtime_error {
    std::string code;
    EngineError(std::string code, const std::string & message) : std::runtime_error(message), code(std::move(code)) {}
};

void log_callback(ggml_log_level level, const char * text, void *) {
    if (level == GGML_LOG_LEVEL_ERROR) {
        __android_log_print(ANDROID_LOG_ERROR, kTag, "%s", text);
    } else if (level == GGML_LOG_LEVEL_WARN) {
        __android_log_print(ANDROID_LOG_WARN, kTag, "%s", text);
    }
}

/// The vision encoder runs a whole graph per picture; this callback makes it stop at checkpoints spread through the
/// graph. Observing every 32nd node splits the graph into a few dozen pieces (one synchronization each); once
/// cancelled, every remaining piece stops after its first node, so a cancelled picture ends within a piece.
struct VisionCancel {
    std::atomic<bool> * cancelled = nullptr;
    int nodes = 0;
};

bool vision_eval(struct ggml_tensor *, bool ask, void * data) {
    auto * check = static_cast<VisionCancel *>(data);
    if (ask) return check->cancelled->load() || (++check->nodes % 32) == 0;
    return !check->cancelled->load();
}

/// Hands memory the allocator keeps after a model is freed back to the system; otherwise the weights' heap stays
/// resident (hundreds of MB) after an unload. Older systems ignore the stronger request.
void return_freed_memory() {
    // mallopt exists from API 26 (the plugin supports 24): looked up at run time.
    using Mallopt = int (*)(int, int);
    static const auto purge = reinterpret_cast<Mallopt>(dlsym(RTLD_DEFAULT, "mallopt"));
    if (purge && purge(M_PURGE_ALL, 0) == 0) purge(M_PURGE, 0);
}

bool decode_abort(void * data) { return static_cast<std::atomic<bool> *>(data)->load(); }

/// One position-taking unit of a prompt: a text token or a whole picture (by id).
struct Item {
    llama_token token = LLAMA_TOKEN_NULL;
    std::string picture;
    bool operator==(const Item & other) const { return token == other.token && picture == other.picture; }
};

struct Picture {
    std::string id;
    uint32_t width = 0, height = 0;
    const unsigned char * rgb = nullptr;
};

struct Turn {
    std::string role, content;
    int pictures = 0;
};

/// Where generated text goes; implemented over the Kotlin sink.
struct Sink {
    virtual ~Sink() = default;
    virtual void text(const std::string & piece) = 0;
    virtual void reasoning(const std::string & piece) = 0;
    virtual void picture(int index, int count) = 0;
};

/// Splits generated text into answer and thinking. With thinking on, the reply opens inside the thinking block when
/// the prompt ends with its start tag; text up to the end tag is reasoning. With thinking off, a block the model
/// writes anyway is dropped. Text that may be the start of a tag is held until it is decided; output is whole UTF-8
/// characters only.
class ReplySplitter {
public:
    ReplySplitter(Sink & sink, bool thinking, std::string start, std::vector<std::string> ends, bool open)
        : sink_(sink), thinking_(thinking), start_(std::move(start)), ends_(std::move(ends)), in_block_(open) {
        if (start_.empty()) start_ = "<think>";
        if (ends_.empty()) ends_ = {"</think>"};
    }

    void add(const std::string & piece) {
        pending_ += piece;
        drain(false);
    }

    void finish() { drain(true); }

private:
    Sink & sink_;
    bool thinking_;
    std::string start_;
    std::vector<std::string> ends_;
    bool in_block_;
    bool answered_ = false;  // answer text has been sent (leading whitespace after a block is dropped until then)
    std::string pending_;

    static size_t complete_utf8(const std::string & s) {
        // Length of the longest prefix that ends on a character boundary.
        size_t n = s.size(), i = n;
        int back = 0;
        while (i > 0 && back < 4) {
            unsigned char c = s[i - 1];
            if ((c & 0xC0) != 0x80) {
                size_t need = c < 0x80 ? 1 : (c >> 5) == 0x6 ? 2 : (c >> 4) == 0xE ? 3 : (c >> 3) == 0x1E ? 4 : 1;
                return (n - (i - 1)) >= need ? n : i - 1;
            }
            --i;
            ++back;
        }
        return n;
    }

    /// Length of a suffix of `text` that is a proper prefix of `tag`.
    static size_t partial_tag(const std::string & text, const std::string & tag) {
        for (size_t len = std::min(text.size(), tag.size() - 1); len > 0; --len) {
            if (text.compare(text.size() - len, len, tag, 0, len) == 0) return len;
        }
        return 0;
    }

    void emit(const std::string & text, bool reasoning) {
        if (text.empty()) return;
        if (reasoning) {
            if (thinking_) sink_.reasoning(text);
            return;
        }
        std::string out = text;
        if (!answered_) {
            out.erase(0, out.find_first_not_of(" \t\r\n"));
            if (out.empty()) return;
            answered_ = true;
        }
        sink_.text(out);
    }

    void drain(bool final) {
        while (!pending_.empty()) {
            if (in_block_) {
                size_t at = std::string::npos, len = 0;
                for (const auto & end : ends_) {
                    size_t found = pending_.find(end);
                    if (found < at) { at = found; len = end.size(); }
                }
                if (at != std::string::npos) {
                    emit(pending_.substr(0, at), true);
                    pending_.erase(0, at + len);
                    in_block_ = false;
                    answered_ = false;
                    continue;
                }
                size_t hold = 0;
                if (!final) for (const auto & end : ends_) hold = std::max(hold, partial_tag(pending_, end));
                // At the end, a character the token limit cut in half is dropped, not sent broken.
                size_t cut = complete_utf8(pending_.substr(0, pending_.size() - hold));
                emit(pending_.substr(0, cut), true);
                if (final) pending_.clear(); else pending_.erase(0, cut);
                return;
            }
            size_t at = answered_ ? std::string::npos : pending_.find(start_);
            // A block opens only before any answer text (a model's own mention of the tag later is text).
            if (at != std::string::npos && pending_.find_first_not_of(" \t\r\n") == at) {
                pending_.erase(0, at + start_.size());
                in_block_ = true;
                continue;
            }
            size_t hold = (!final && !answered_) ? partial_tag(pending_, start_) : 0;
            size_t cut = complete_utf8(pending_.substr(0, pending_.size() - hold));
            emit(pending_.substr(0, cut), false);
            if (final) pending_.clear(); else pending_.erase(0, cut);
            return;
        }
    }
};

class Engine {
public:
    Engine(const std::string & model_path, const std::string & mmproj_path, int threads, int image_max_tokens,
           bool vision_gpu)
        : threads_(threads) {
        vision_cancel_.cancelled = &cancelled_;

        static ggml_backend_dev_t cpu_only[2] = {nullptr, nullptr};
        cpu_only[0] = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_CPU);
        llama_model_params model_params = llama_model_default_params();
        model_params.n_gpu_layers = 0;
        model_params.devices = cpu_only;  // the GPU, if any, is for the vision encoder only
        model_ = llama_model_load_from_file(model_path.c_str(), model_params);
        if (!model_) throw EngineError("load_failed", "Could not read the model");
        vocab_ = llama_model_get_vocab(model_);
        minicpm_ = projector_type(mmproj_path).rfind("minicpmv", 0) == 0;

        ggml_backend_dev_t gpu = vision_gpu ? ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_GPU) : nullptr;
        // The OpenCL device creates its state only when it is first initialized, which the CPU-only model never
        // does, and mtmd reads that state (the buffer alignment) before it initializes the device itself. Holding
        // one backend for the engine's life keeps that state, which the backend's reference count would free.
        if (gpu) {
            gpu_backend_ = ggml_backend_dev_init(gpu, nullptr);
            if (!gpu_backend_) gpu = nullptr;
        }
        vision_ = open_vision(mmproj_path, image_max_tokens, gpu);
        if (!vision_ && gpu) {
            __android_log_print(ANDROID_LOG_WARN, kTag, "GPU vision encoder failed; using the CPU");
            release_gpu();
            vision_ = open_vision(mmproj_path, image_max_tokens, nullptr);
        }
        if (!vision_) {
            release_gpu();
            llama_model_free(model_);
            throw EngineError("load_failed", "Could not read the vision projector");
        }
        vision_on_gpu_ = gpu != nullptr && vision_gpu_ok_;
        try {
            templates_ = common_chat_templates_init(model_, "");
        } catch (const std::exception &) {
            templates_.reset();
        }
        if (!templates_) {
            mtmd_free(vision_);
            release_gpu();
            llama_model_free(model_);
            throw EngineError("load_failed", "Could not read the chat template");
        }
    }

    ~Engine() {
        if (ctx_) llama_free(ctx_);
        if (vision_) mtmd_free(vision_);
        release_gpu();
        if (model_) llama_model_free(model_);
    }

    bool vision_on_gpu() const { return vision_on_gpu_; }

    void cancel() { cancelled_.store(true); }

    /// Engine thread, before a turn's own work (decoding its pictures) starts: a cancel from now on ends it.
    void reset_cancel() { cancelled_.store(false); }

    /// Engine thread, between turns (memory pressure): what is kept between turns goes; the weights stay.
    void trim() { forget(); }

    /// Returns {prompt tokens, output tokens}.
    std::pair<int, int> generate(const std::vector<Turn> & turns, const std::vector<Picture> & pictures,
                                 int context_tokens, int max_tokens, bool thinking, Sink & sink) {
        check_cancelled();
        ensure_context(context_tokens);

        // A marker that no message can contain marks where each picture goes; it is never tokenized.
        std::string marker = "<nova-picture-" + std::to_string(std::random_device{}()) + ">";
        std::vector<common_chat_msg> messages;
        size_t picture_count = 0;
        for (const auto & turn : turns) {
            common_chat_msg message;
            message.role = turn.role;
            for (int i = 0; i < turn.pictures; i++) message.content += marker;
            if (turn.pictures > 0 && !turn.content.empty()) message.content += "\n";
            message.content += turn.content;
            picture_count += turn.pictures;
            messages.push_back(std::move(message));
        }
        if (picture_count != pictures.size()) throw EngineError("invalid_arguments", "Picture count mismatch");

        common_chat_templates_inputs inputs;
        inputs.messages = messages;
        inputs.use_jinja = true;
        inputs.enable_thinking = thinking;
        inputs.add_generation_prompt = false;
        common_chat_params history, full;
        try {
            history = common_chat_templates_apply(templates_.get(), inputs);
            inputs.add_generation_prompt = true;
            full = common_chat_templates_apply(templates_.get(), inputs);
        } catch (const std::exception & error) {
            throw EngineError("generation_failed", std::string("Chat template: ") + error.what());
        }
        const std::string history_text = history.prompt.str(), full_text = full.prompt.str();
        // The reply's opening (generation prompt) is evaluated after the checkpoint; when the template does not
        // render it as a plain continuation, there is no checkpoint and the whole prompt is evaluated every turn.
        const bool separable = full_text.size() > history_text.size() && full_text.compare(0, history_text.size(), history_text) == 0;
        const common_chat_prompt & body = separable ? history.prompt : full.prompt;
        const std::string opening = separable ? full_text.substr(history_text.size()) : "";

        // Text parts are tokenized with special tokens only where the template wrote them, never in user text.
        std::vector<std::unique_ptr<mtmd_bitmap, decltype(&mtmd_bitmap_free)>> bitmaps;
        for (const auto & picture : pictures) {
            bitmaps.emplace_back(mtmd_bitmap_init(picture.width, picture.height, picture.rgb), &mtmd_bitmap_free);
            if (!bitmaps.back()) throw EngineError("invalid_arguments", "Bad picture");
            mtmd_bitmap_set_id(bitmaps.back().get(), picture.id.c_str());
        }
        std::vector<std::string> texts;
        std::vector<std::pair<size_t, bool>> text_parts;  // index into texts, parse_special
        std::vector<int> order;                           // >= 0: text_parts index, < 0: -(bitmap + 1)
        size_t next_bitmap = 0;
        texts.reserve(body.parts.size() * 2 + pictures.size() + 1);
        for (const auto & part : body.parts) {
            size_t from = 0;
            while (true) {
                size_t at = part.text.find(marker, from);
                std::string segment = part.text.substr(from, at == std::string::npos ? std::string::npos : at - from);
                if (!segment.empty()) {
                    texts.push_back(std::move(segment));
                    text_parts.emplace_back(texts.size() - 1, !part.is_input);
                    order.push_back(static_cast<int>(text_parts.size()) - 1);
                }
                if (at == std::string::npos) break;
                if (next_bitmap >= bitmaps.size()) throw EngineError("invalid_arguments", "Picture count mismatch");
                order.push_back(-static_cast<int>(++next_bitmap));
                from = at + marker.size();
            }
        }
        if (next_bitmap != bitmaps.size()) throw EngineError("invalid_arguments", "Picture count mismatch");
        std::vector<mtmd_input_text> inputs_text(text_parts.size());
        std::vector<mtmd_input_part> parts;
        for (int entry : order) {
            if (entry >= 0) {
                auto & input = inputs_text[entry];
                const std::string & text = texts[text_parts[entry].first];
                input = {text.c_str(), text.size(), false, text_parts[entry].second};
                parts.push_back({&input, nullptr});
            } else {
                parts.push_back({nullptr, bitmaps[-entry - 1].get()});
            }
        }
        std::vector<const mtmd_input_part *> part_pointers;
        for (auto & part : parts) part_pointers.push_back(&part);
        std::unique_ptr<mtmd_input_chunks, decltype(&mtmd_input_chunks_free)> chunks(mtmd_input_chunks_init(), &mtmd_input_chunks_free);
        if (mtmd_tokenize_from_parts(vision_, chunks.get(), part_pointers.data(), part_pointers.size(), true) != 0) {
            throw EngineError("invalid_arguments", "Could not read the pictures");
        }
        std::vector<llama_token> opening_tokens = tokenize(opening);

        std::vector<Item> items;
        const size_t n_chunks = mtmd_input_chunks_size(chunks.get());
        for (size_t i = 0; i < n_chunks; i++) {
            const mtmd_input_chunk * chunk = mtmd_input_chunks_get(chunks.get(), i);
            if (mtmd_input_chunk_get_type(chunk) == MTMD_INPUT_CHUNK_TYPE_TEXT) {
                size_t n = 0;
                const llama_token * tokens = mtmd_input_chunk_get_tokens_text(chunk, &n);
                for (size_t t = 0; t < n; t++) items.push_back({tokens[t], ""});
            } else {
                items.push_back({LLAMA_TOKEN_NULL, mtmd_input_chunk_get_id(chunk)});
            }
        }

        // A picture can take more cache cells than positions (Qwen's M-RoPE grid): budget the larger of the two.
        const size_t prompt_cells = std::max<size_t>(mtmd_helper_get_n_tokens(chunks.get()),
                                                     static_cast<size_t>(mtmd_helper_get_n_pos(chunks.get())));
        const int prompt_tokens = static_cast<int>(prompt_cells + opening_tokens.size());
        const int room = llama_n_ctx(ctx_) - prompt_tokens - 1;
        if (room <= 0) throw EngineError("context_overflow", "The conversation does not fit the context");
        max_tokens = std::min(max_tokens, room);

        // Resume from the checkpoint when this prompt continues the conversation it was taken from.
        llama_memory_t memory = llama_get_memory(ctx_);
        size_t start = 0;
        llama_pos n_past = 0;
        const bool continues = separable && !checkpoint_.empty() && checkpoint_items_.size() <= items.size() &&
                               std::equal(checkpoint_items_.begin(), checkpoint_items_.end(), items.begin());
        llama_memory_clear(memory, true);
        if (continues && llama_state_seq_set_data(ctx_, checkpoint_.data(), checkpoint_.size(), 0) == checkpoint_.size()) {
            start = checkpoint_items_.size();
            n_past = checkpoint_pos_;
        } else {
            llama_memory_clear(memory, true);
            forget_checkpoint();
        }

        // Pictures this turn must encode, for the progress events.
        int to_encode = 0, encoded = 0;
        {
            size_t offset = 0;
            for (size_t i = 0; i < n_chunks; i++) {
                const mtmd_input_chunk * chunk = mtmd_input_chunks_get(chunks.get(), i);
                const bool text = mtmd_input_chunk_get_type(chunk) == MTMD_INPUT_CHUNK_TYPE_TEXT;
                size_t n = text ? mtmd_input_chunk_get_n_tokens(chunk) : 1;
                if (!text && offset >= start && !find_embedding(mtmd_input_chunk_get_id(chunk))) to_encode++;
                offset += n;
            }
        }

        size_t offset = 0;
        for (size_t i = 0; i < n_chunks; i++) {
            const mtmd_input_chunk * chunk = mtmd_input_chunks_get(chunks.get(), i);
            if (mtmd_input_chunk_get_type(chunk) == MTMD_INPUT_CHUNK_TYPE_TEXT) {
                size_t n = 0;
                const llama_token * tokens = mtmd_input_chunk_get_tokens_text(chunk, &n);
                if (offset + n > start) {
                    size_t from = start > offset ? start - offset : 0;
                    const bool last = !separable && i == n_chunks - 1;
                    decode_tokens(tokens + from, n - from, n_past, last);
                }
                offset += n;
                continue;
            }
            if (offset++ < start) continue;
            const std::string id = mtmd_input_chunk_get_id(chunk);
            std::vector<float> * embedding = find_embedding(id);
            if (!embedding) {
                sink.picture(++encoded, to_encode);
                vision_cancel_.nodes = 0;
                if (mtmd_encode_chunk(vision_, chunk) != 0) throw EngineError("generation_failed", "Could not read a picture");
                check_cancelled();
                const size_t size = mtmd_input_chunk_get_n_tokens(chunk) * static_cast<size_t>(llama_model_n_embd_inp(model_));
                const float * output = mtmd_get_output_embd(vision_);
                embeddings_.emplace_front(id, std::vector<float>(output, output + size));
                while (embeddings_.size() > kKeptPictures) embeddings_.pop_back();
                embedding = &embeddings_.front().second;
            }
            llama_pos next = n_past;
            const int32_t failed = mtmd_helper_decode_image_chunk(vision_, ctx_, chunk, embedding->data(), n_past, 0,
                                                                  kBatch, &next, nullptr, nullptr);
            check_cancelled();
            if (failed != 0) throw EngineError("generation_failed", "Could not decode a picture");
            n_past = next;
        }

        if (separable) {
            const size_t size = llama_state_seq_get_size(ctx_, 0);
            checkpoint_.resize(size);
            if (llama_state_seq_get_data(ctx_, checkpoint_.data(), size, 0) == size) {
                checkpoint_items_ = items;
                checkpoint_pos_ = n_past;
            } else {
                forget_checkpoint();
            }
            decode_tokens(opening_tokens.data(), opening_tokens.size(), n_past, true);
        }

        const bool opens_thinking = thinking && !full.thinking_start_tag.empty() &&
                                    ends_with(trimmed_end(opening), trimmed_end(full.thinking_start_tag));
        ReplySplitter splitter(sink, thinking, full.thinking_start_tag, full.thinking_end_tags, opens_thinking);
        std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(make_sampler(thinking), &llama_sampler_free);
        int output = 0;
        std::string piece;
        while (output < max_tokens) {
            check_cancelled();
            const llama_token token = llama_sampler_sample(sampler.get(), ctx_, -1);
            if (llama_vocab_is_eog(vocab_, token)) break;
            output++;
            piece.assign(64, '\0');
            int n = llama_token_to_piece(vocab_, token, piece.data(), piece.size(), 0, true);
            if (n < 0) {
                piece.assign(-n, '\0');
                n = llama_token_to_piece(vocab_, token, piece.data(), piece.size(), 0, true);
            }
            piece.resize(std::max(n, 0));
            splitter.add(piece);
            decode_tokens(&token, 1, n_past, true);
        }
        check_cancelled();
        splitter.finish();
        return {prompt_tokens, output};
    }

private:
    llama_model * model_ = nullptr;
    const llama_vocab * vocab_ = nullptr;
    mtmd_context * vision_ = nullptr;
    ggml_backend_t gpu_backend_ = nullptr;  // keeps the GPU device initialized while the vision encoder uses it
    llama_context * ctx_ = nullptr;
    common_chat_templates_ptr templates_;
    int threads_;
    int context_tokens_ = 0;
    bool vision_on_gpu_ = false, vision_gpu_ok_ = false;
    bool minicpm_ = false;  // MiniCPM-V samples as its model card says
    std::atomic<bool> cancelled_{false};
    VisionCancel vision_cancel_;
    std::vector<uint8_t> checkpoint_;
    std::vector<Item> checkpoint_items_;
    llama_pos checkpoint_pos_ = 0;
    std::list<std::pair<std::string, std::vector<float>>> embeddings_;  // most recent first

    /// The projector's `clip.projector_type` (`minicpmv4_7`, `qwen3vl_merger`, ...), read from its header only.
    static std::string projector_type(const std::string & path) {
        gguf_init_params params = {/* no_alloc */ true, /* ctx */ nullptr};
        gguf_context * gguf = gguf_init_from_file(path.c_str(), params);
        if (!gguf) return "";
        std::string type;
        const int64_t key = gguf_find_key(gguf, "clip.projector_type");
        if (key >= 0 && gguf_get_kv_type(gguf, key) == GGUF_TYPE_STRING) type = gguf_get_val_str(gguf, key);
        gguf_free(gguf);
        return type;
    }

    void release_gpu() {
        if (gpu_backend_) ggml_backend_free(gpu_backend_);
        gpu_backend_ = nullptr;
    }

    static bool ends_with(const std::string & s, const std::string & suffix) {
        return s.size() >= suffix.size() && s.compare(s.size() - suffix.size(), suffix.size(), suffix) == 0;
    }

    static std::string trimmed_end(const std::string & s) {
        size_t end = s.find_last_not_of(" \t\r\n");
        return end == std::string::npos ? "" : s.substr(0, end + 1);
    }

    mtmd_context * open_vision(const std::string & path, int image_max_tokens, ggml_backend_dev_t gpu) {
        mtmd_context_params params = mtmd_context_params_default();
        params.use_gpu = gpu != nullptr;
        params.device = gpu;
        params.print_timings = false;
        params.n_threads = threads_;
        params.image_max_tokens = image_max_tokens > 0 ? image_max_tokens : -1;
        // Warming up compiles the GPU kernels at load (cached on disk afterwards); on the CPU it would only cost time.
        params.warmup = gpu != nullptr;
        params.cb_eval = vision_eval;
        params.cb_eval_user_data = &vision_cancel_;
        mtmd_context * context = mtmd_init_from_file(path.c_str(), model_, params);
        if (context && gpu) vision_gpu_ok_ = true;
        return context;
    }

    void ensure_context(int context_tokens) {
        if (ctx_ && context_tokens == context_tokens_) return;
        if (ctx_) llama_free(ctx_);
        ctx_ = nullptr;
        forget();
        llama_context_params params = llama_context_default_params();
        params.n_ctx = context_tokens;
        params.n_batch = kBatch;
        params.n_ubatch = kBatch;
        params.n_seq_max = 1;
        params.n_threads = threads_;
        params.n_threads_batch = threads_;
        params.no_perf = true;
        params.op_offload = false;
        ctx_ = llama_init_from_model(model_, params);
        if (!ctx_) throw EngineError("generation_failed", "Could not create the context");
        llama_set_abort_callback(ctx_, decode_abort, &cancelled_);
        context_tokens_ = context_tokens;
    }

    void forget_checkpoint() {
        checkpoint_.clear();
        checkpoint_.shrink_to_fit();
        checkpoint_items_.clear();
        checkpoint_pos_ = 0;
    }

    void forget() {
        forget_checkpoint();
        embeddings_.clear();
    }

    std::vector<float> * find_embedding(const std::string & id) {
        for (auto it = embeddings_.begin(); it != embeddings_.end(); ++it) {
            if (it->first == id) {
                embeddings_.splice(embeddings_.begin(), embeddings_, it);
                return &embeddings_.front().second;
            }
        }
        return nullptr;
    }

    void check_cancelled() {
        if (cancelled_.load()) {
            // The context's state is past the checkpoint or partial: the next turn restores or starts over.
            throw EngineError("cancelled", "Cancelled");
        }
    }

    std::vector<llama_token> tokenize(const std::string & text) {
        if (text.empty()) return {};
        std::vector<llama_token> tokens(text.size() + 8);
        int n = llama_tokenize(vocab_, text.c_str(), text.size(), tokens.data(), tokens.size(), false, true);
        if (n < 0) {
            tokens.resize(-n);
            n = llama_tokenize(vocab_, text.c_str(), text.size(), tokens.data(), tokens.size(), false, true);
        }
        tokens.resize(std::max(n, 0));
        return tokens;
    }

    void decode_tokens(const llama_token * tokens, size_t n, llama_pos & n_past, bool logits_last) {
        std::unique_ptr<llama_batch_ext, decltype(&llama_batch_ext_free)> batch(llama_batch_ext_init(ctx_), &llama_batch_ext_free);
        size_t i = 0;
        while (i < n) {
            llama_batch_ext_clear(batch.get());
            int32_t index = -1;
            for (int added = 0; i < n && added < kBatch; i++, added++) {
                index = llama_batch_ext_add_token(batch.get(), 0, tokens[i]);
                if (index < 0) throw EngineError("generation_failed", "Batch full");
                llama_pos pos = n_past++;
                llama_batch_ext_set_pos(batch.get(), index, &pos);
            }
            if (logits_last && i == n) llama_batch_ext_set_output_logits(batch.get(), index, true);
            const int32_t result = llama_process(ctx_, LLAMA_PROCESS_TYPE_DECODE, batch.get());
            check_cancelled();
            if (result == 1) throw EngineError("context_overflow", "The context is full");
            if (result != 0) throw EngineError("generation_failed", "Decoding failed");
        }
    }

    llama_sampler * make_sampler(bool thinking) {
        // The model cards' sampling: MiniCPM-V's, and Qwen3.5's for thinking and non-thinking replies.
        // Penalties after top-k: they scan every candidate.
        const int32_t n_vocab = llama_vocab_n_tokens(vocab_);
        llama_sampler * chain = llama_sampler_chain_init(llama_sampler_chain_default_params());
        if (minicpm_) {
            llama_sampler_chain_add(chain, llama_sampler_init_top_k(100));
            llama_sampler_chain_add(chain, llama_sampler_init_penalties(n_vocab, 64, 1.03f, 0.0f, 0.0f));
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(0.95f, 1));
            llama_sampler_chain_add(chain, llama_sampler_init_temp(0.7f));
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_top_k(20));
            llama_sampler_chain_add(chain, llama_sampler_init_penalties(n_vocab, 64, 1.0f, 0.0f, 1.5f));
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(thinking ? 0.95f : 0.8f, 1));
            llama_sampler_chain_add(chain, llama_sampler_init_temp(thinking ? 1.0f : 0.7f));
        }
        llama_sampler_chain_add(chain, llama_sampler_init_dist(std::random_device{}()));
        return chain;
    }
};

// ---------------------------------------------------------------------------------------------------------------
// JNI

void throw_engine(JNIEnv * env, const std::string & code, const std::string & message) {
    jclass type = env->FindClass("com/nova/nova_local_ai/LlamaException");
    jmethodID init = env->GetMethodID(type, "<init>", "(Ljava/lang/String;Ljava/lang/String;)V");
    jstring jcode = env->NewStringUTF(code.c_str());
    jstring jmessage = env->NewStringUTF(message.c_str());
    env->Throw(static_cast<jthrowable>(env->NewObject(type, init, jcode, jmessage)));
}

std::string string_of(JNIEnv * env, jstring value) {
    if (!value) return "";
    std::string out;
    // Modified UTF-8 differs from UTF-8 only for NUL and supplementary characters; go through bytes instead.
    jclass string_class = env->FindClass("java/lang/String");
    jmethodID get_bytes = env->GetMethodID(string_class, "getBytes", "(Ljava/lang/String;)[B");
    jstring charset = env->NewStringUTF("UTF-8");
    auto bytes = static_cast<jbyteArray>(env->CallObjectMethod(value, get_bytes, charset));
    const jsize n = env->GetArrayLength(bytes);
    out.assign(n, '\0');
    env->GetByteArrayRegion(bytes, 0, n, reinterpret_cast<jbyte *>(out.data()));
    env->DeleteLocalRef(bytes);
    env->DeleteLocalRef(charset);
    return out;
}

class JniSink : public Sink {
public:
    JniSink(JNIEnv * env, jobject sink) : env_(env), sink_(sink) {
        jclass type = env->GetObjectClass(sink);
        text_ = env->GetMethodID(type, "text", "([B)V");
        reasoning_ = env->GetMethodID(type, "reasoning", "([B)V");
        picture_ = env->GetMethodID(type, "picture", "(II)V");
    }
    void text(const std::string & piece) override { send(text_, piece); }
    void reasoning(const std::string & piece) override { send(reasoning_, piece); }
    void picture(int index, int count) override {
        env_->CallVoidMethod(sink_, picture_, index, count);
        rethrow();
    }

private:
    JNIEnv * env_;
    jobject sink_;
    jmethodID text_, reasoning_, picture_;
    void send(jmethodID method, const std::string & piece) {
        jbyteArray bytes = env_->NewByteArray(static_cast<jsize>(piece.size()));
        env_->SetByteArrayRegion(bytes, 0, static_cast<jsize>(piece.size()), reinterpret_cast<const jbyte *>(piece.data()));
        env_->CallVoidMethod(sink_, method, bytes);
        env_->DeleteLocalRef(bytes);
        rethrow();
    }
    /// A Kotlin exception in the sink ends the generation; it stays pending and reaches the caller.
    void rethrow() {
        if (env_->ExceptionCheck()) throw EngineError("generation_failed", "Sink failed");
    }
};

}  // namespace

extern "C" {

JNIEXPORT void JNICALL Java_com_nova_nova_1local_1ai_LlamaNative_init(JNIEnv * env, jobject, jstring library_dir,
                                                                       jstring kernel_cache_dir) {
    const std::string cache = string_of(env, kernel_cache_dir);
    setenv("GGML_OPENCL_KERNEL_CACHE_DIR", cache.c_str(), 1);
    llama_log_set(log_callback, nullptr);
    mtmd_helper_log_set(log_callback, nullptr);
    ggml_backend_load_all_from_path(string_of(env, library_dir).c_str());
    llama_backend_init();
}

JNIEXPORT jlong JNICALL Java_com_nova_nova_1local_1ai_LlamaNative_load(JNIEnv * env, jobject, jstring model,
                                                                        jstring mmproj, jint threads,
                                                                        jint image_max_tokens, jboolean vision_gpu) {
    try {
        return reinterpret_cast<jlong>(new Engine(string_of(env, model), string_of(env, mmproj), threads,
                                                  image_max_tokens, vision_gpu == JNI_TRUE));
    } catch (const EngineError & error) {
        throw_engine(env, error.code, error.what());
    } catch (const std::exception & error) {
        throw_engine(env, "load_failed", error.what());
    }
    return 0;
}

JNIEXPORT jboolean JNICALL Java_com_nova_nova_1local_1ai_LlamaNative_visionOnGpu(JNIEnv *, jobject, jlong handle) {
    return reinterpret_cast<Engine *>(handle)->vision_on_gpu() ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jintArray JNICALL Java_com_nova_nova_1local_1ai_LlamaNative_generate(
    JNIEnv * env, jobject, jlong handle, jobjectArray roles, jobjectArray contents, jintArray picture_counts,
    jobjectArray picture_ids, jintArray widths, jintArray heights, jobjectArray pixels, jint context_tokens,
    jint max_tokens, jboolean thinking, jobject sink) {
    auto * engine = reinterpret_cast<Engine *>(handle);
    // Everything that allocates is inside: no C++ exception may leave a JNI call.
    try {
        const jsize n_turns = env->GetArrayLength(roles);
        std::vector<jint> counts(n_turns);
        env->GetIntArrayRegion(picture_counts, 0, n_turns, counts.data());
        std::vector<Turn> turns;
        for (jsize i = 0; i < n_turns; i++) {
            auto role = static_cast<jstring>(env->GetObjectArrayElement(roles, i));
            auto content = static_cast<jstring>(env->GetObjectArrayElement(contents, i));
            turns.push_back({string_of(env, role), string_of(env, content), counts[i]});
            env->DeleteLocalRef(role);
            env->DeleteLocalRef(content);
        }
        const jsize n_pictures = env->GetArrayLength(picture_ids);
        std::vector<jint> w(n_pictures), h(n_pictures);
        env->GetIntArrayRegion(widths, 0, n_pictures, w.data());
        env->GetIntArrayRegion(heights, 0, n_pictures, h.data());
        std::vector<std::vector<unsigned char>> buffers(n_pictures);
        std::vector<Picture> pictures;
        for (jsize i = 0; i < n_pictures; i++) {
            auto id = static_cast<jstring>(env->GetObjectArrayElement(picture_ids, i));
            auto data = static_cast<jbyteArray>(env->GetObjectArrayElement(pixels, i));
            const jsize size = env->GetArrayLength(data);
            if (w[i] <= 0 || h[i] <= 0 || static_cast<int64_t>(w[i]) * h[i] * 3 != size) {
                throw_engine(env, "invalid_arguments", "Bad picture size");
                return nullptr;
            }
            buffers[i].resize(size);
            env->GetByteArrayRegion(data, 0, size, reinterpret_cast<jbyte *>(buffers[i].data()));
            pictures.push_back({string_of(env, id), static_cast<uint32_t>(w[i]), static_cast<uint32_t>(h[i]), buffers[i].data()});
            env->DeleteLocalRef(id);
            env->DeleteLocalRef(data);
        }
        JniSink callbacks(env, sink);
        auto [prompt, output] = engine->generate(turns, pictures, context_tokens, max_tokens, thinking == JNI_TRUE, callbacks);
        jintArray result = env->NewIntArray(2);
        const jint values[2] = {prompt, output};
        env->SetIntArrayRegion(result, 0, 2, values);
        return result;
    } catch (const EngineError & error) {
        if (!env->ExceptionCheck()) throw_engine(env, error.code, error.what());
    } catch (const std::exception & error) {
        if (!env->ExceptionCheck()) throw_engine(env, "generation_failed", error.what());
    }
    return nullptr;
}

JNIEXPORT void JNICALL Java_com_nova_nova_1local_1ai_LlamaNative_cancel(JNIEnv *, jobject, jlong handle) {
    reinterpret_cast<Engine *>(handle)->cancel();
}

JNIEXPORT void JNICALL Java_com_nova_nova_1local_1ai_LlamaNative_resetCancel(JNIEnv *, jobject, jlong handle) {
    reinterpret_cast<Engine *>(handle)->reset_cancel();
}

JNIEXPORT void JNICALL Java_com_nova_nova_1local_1ai_LlamaNative_trim(JNIEnv *, jobject, jlong handle) {
    reinterpret_cast<Engine *>(handle)->trim();
    return_freed_memory();
}

JNIEXPORT void JNICALL Java_com_nova_nova_1local_1ai_LlamaNative_free(JNIEnv *, jobject, jlong handle) {
    delete reinterpret_cast<Engine *>(handle);
    return_freed_memory();
}

}  // extern "C"
