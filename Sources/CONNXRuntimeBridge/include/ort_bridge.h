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

/// 销毁会话与环境对象，立即向操作系统归还模型占用的内存
void aura_ort_destroy_runner(AuraOrtRunner* runner);

#ifdef __cplusplus
}
#endif

#endif /* AURA_ORT_BRIDGE_H */
