#ifndef AURA_ORT_BRIDGE_H
#define AURA_ORT_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 不透明的按需 ONNX Runtime 会话句柄（支持空闲立即销毁释放全部模型权重内存）
typedef struct AuraOrtRunner AuraOrtRunner;

/// 动态加载指定路径的 libonnxruntime.dylib 并初始化 Camie-Tagger-v2 推理会话
/// 失败时返回 NULL，并将人类可读错误原因写入 err_buf
AuraOrtRunner* aura_ort_create_runner(
    const char* dylib_path,
    const char* model_path,
    int intra_op_threads,
    char* err_buf,
    size_t err_buf_len
);

/// 查询模型输出维度（例如 Camie-Tagger-v2 返回 70527）
size_t aura_ort_output_dimension(const AuraOrtRunner* runner);

/// 执行单帧 [1, 3, 512, 512] NCHW float32 推理，优先提取 refined_predictions 输出张量（未做 Sigmoid 的原始 logits）
/// 成功返回 0，失败返回非 0 并填充 err_buf
int aura_ort_run_camie_512(
    AuraOrtRunner* runner,
    const float* input_nchw,
    float* out_logits,
    size_t out_logits_capacity,
    char* err_buf,
    size_t err_buf_len
);

/// 动态加载 libonnxruntime.dylib 并按指定输出节点名初始化通用视觉模型会话
/// - preferred_output_name: 例如 Kaloscope 3.0 传 "style"（自动剪枝大分类头仅算 256 维画风向量），anime-aesthetic 传 "score"；传 NULL 则默认绑定第 0 个输出
AuraOrtRunner* aura_ort_create_named_runner(
    const char* dylib_path,
    const char* model_path,
    const char* preferred_output_name,
    int intra_op_threads,
    char* err_buf,
    size_t err_buf_len
);

/// 执行任意正方形分辨率 [1, 3, input_dim, input_dim] NCHW float32 单帧推理，写出实际输出元素并返回 0（失败返回非 0）
int aura_ort_run_square_nchw(
    AuraOrtRunner* runner,
    int32_t input_dim,
    const float* input_nchw,
    float* out_values,
    size_t out_capacity,
    char* err_buf,
    size_t err_buf_len
);

/// 动态加载 libonnxruntime.dylib 并同时绑定两个指定输出节点（例如 Kaloscope 3.0 同时提取 "logits" 44,129 维画师分布与 "style" 256 维画风向量）
AuraOrtRunner* aura_ort_create_dual_runner(
    const char* dylib_path,
    const char* model_path,
    const char* output_name_0,
    const char* output_name_1,
    int intra_op_threads,
    char* err_buf,
    size_t err_buf_len
);

/// 单次执行 [1, 3, input_dim, input_dim] NCHW float32 双输出推理，同时写出两个目标输出张量（成功返回 0）
int aura_ort_run_dual_square_nchw(
    AuraOrtRunner* runner,
    int32_t input_dim,
    const float* input_nchw,
    float* out_0,
    size_t out_0_capacity,
    float* out_1,
    size_t out_1_capacity,
    char* err_buf,
    size_t err_buf_len
);

/// 销毁会话与环境对象，立即向操作系统归还模型占用的内存
void aura_ort_destroy_runner(AuraOrtRunner* runner);

#ifdef __cplusplus
}
#endif

#endif /* AURA_ORT_BRIDGE_H */
