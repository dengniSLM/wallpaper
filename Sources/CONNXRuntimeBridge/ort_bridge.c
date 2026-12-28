#include "include/ort_bridge.h"
#include "vendor/onnxruntime_c_api.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct AuraOrtRunner {
    void* dylib_handle;
    const OrtApi* api;
    OrtEnv* env;
    OrtSessionOptions* session_opts;
    OrtSession* session;
    OrtMemoryInfo* memory_info;
    char* input_name;
    char* target_output_name;
    char* secondary_output_name;
    size_t num_classes;
    size_t secondary_num_classes;
};

static void write_err(char* buf, size_t len, const char* msg) {
    if (!buf || len == 0) return;
    snprintf(buf, len, "%s", msg ? msg : "Unknown ONNX Runtime error");
}

static int check_ort_status(const OrtApi* api, OrtStatus* status, char* err_buf, size_t err_buf_len) {
    if (status == NULL) return 0;
    const char* msg = api->GetErrorMessage(status);
    write_err(err_buf, err_buf_len, msg);
    api->ReleaseStatus(status);
    return -1;
}

AuraOrtRunner* aura_ort_create_runner(
    const char* dylib_path,
    const char* model_path,
    int intra_op_threads,
    char* err_buf,
    size_t err_buf_len
) {
    if (!dylib_path || !model_path) {
        write_err(err_buf, err_buf_len, "Invalid dylib_path or model_path");
        return NULL;
    }

    void* handle = dlopen(dylib_path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        const char* dl_err = dlerror();
        write_err(err_buf, err_buf_len, dl_err ? dl_err : "dlopen failed for libonnxruntime");
        return NULL;
    }

    typedef const OrtApiBase* (*OrtGetApiBaseFn)(void);
    OrtGetApiBaseFn get_api_base = (OrtGetApiBaseFn)dlsym(handle, "OrtGetApiBase");
    if (!get_api_base) {
        write_err(err_buf, err_buf_len, "Symbol OrtGetApiBase not found in dylib");
        dlclose(handle);
        return NULL;
    }

    const OrtApiBase* api_base = get_api_base();
    // 使用稳定的 ORT C API v17 兼容版本请求函数表，向前兼容 1.17 ~ 1.32+ 所有官方动态库
    const OrtApi* api = api_base ? api_base->GetApi(17) : NULL;
    if (!api && api_base) {
        api = api_base->GetApi(ORT_API_VERSION);
    }
    if (!api) {
        write_err(err_buf, err_buf_len, "Incompatible ONNX Runtime API version");
        dlclose(handle);
        return NULL;
    }

    AuraOrtRunner* runner = (AuraOrtRunner*)calloc(1, sizeof(AuraOrtRunner));
    if (!runner) {
        write_err(err_buf, err_buf_len, "Out of memory allocating runner");
        dlclose(handle);
        return NULL;
    }
    runner->dylib_handle = handle;
    runner->api = api;

    if (check_ort_status(api, api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "AuraWallCamie", &runner->env), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    if (check_ort_status(api, api->CreateSessionOptions(&runner->session_opts), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    (void)api->SetSessionGraphOptimizationLevel(runner->session_opts, ORT_ENABLE_ALL);
    if (intra_op_threads > 0) {
        OrtStatus* st = api->SetIntraOpNumThreads(runner->session_opts, intra_op_threads);
        if (st) api->ReleaseStatus(st);
    }

    if (check_ort_status(api, api->CreateSession(runner->env, model_path, runner->session_opts, &runner->session), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    if (check_ort_status(api, api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &runner->memory_info), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    OrtAllocator* allocator = NULL;
    if (check_ort_status(api, api->GetAllocatorWithDefaultOptions(&allocator), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    char* in_name_ort = NULL;
    if (check_ort_status(api, api->SessionGetInputName(runner->session, 0, allocator, &in_name_ort), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }
    runner->input_name = strdup(in_name_ort);
    (void)api->AllocatorFree(allocator, in_name_ort);

    size_t out_count = 0;
    if (check_ort_status(api, api->SessionGetOutputCount(runner->session, &out_count), err_buf, err_buf_len) != 0 || out_count == 0) {
        write_err(err_buf, err_buf_len, "Model has no outputs");
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    // Camie-Tagger-v2: outputs[0]=initial_predictions, outputs[1]=refined_predictions, outputs[2]=selected_candidates
    size_t target_out_idx = (out_count >= 2) ? 1 : 0;
    char* out_name_ort = NULL;
    if (check_ort_status(api, api->SessionGetOutputName(runner->session, target_out_idx, allocator, &out_name_ort), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }
    runner->target_output_name = strdup(out_name_ort);
    (void)api->AllocatorFree(allocator, out_name_ort);

    // 探测输出类别维数（默认 70527）
    runner->num_classes = 70527;
    OrtTypeInfo* type_info = NULL;
    if (api->SessionGetOutputTypeInfo(runner->session, target_out_idx, &type_info) == NULL && type_info != NULL) {
        const OrtTensorTypeAndShapeInfo* shape_info = NULL;
        if (api->CastTypeInfoToTensorInfo(type_info, &shape_info) == NULL && shape_info != NULL) {
            size_t dim_count = 0;
            if (api->GetDimensionsCount(shape_info, &dim_count) == NULL && dim_count >= 2) {
                int64_t dims[4] = {0};
                if (dim_count <= 4 && api->GetDimensions(shape_info, dims, dim_count) == NULL) {
                    if (dims[dim_count - 1] > 0) {
                        runner->num_classes = (size_t)dims[dim_count - 1];
                    }
                }
            }
        }
        api->ReleaseTypeInfo(type_info);
    }

    return runner;
}

size_t aura_ort_output_dimension(const AuraOrtRunner* runner) {
    return runner ? runner->num_classes : 0;
}

int aura_ort_run_camie_512(
    AuraOrtRunner* runner,
    const float* input_nchw,
    float* out_logits,
    size_t out_logits_capacity,
    char* err_buf,
    size_t err_buf_len
) {
    if (!runner || !runner->api || !runner->session || !input_nchw || !out_logits) {
        write_err(err_buf, err_buf_len, "Invalid runner or tensor buffers");
        return -1;
    }

    const OrtApi* api = runner->api;
    int64_t input_shape[4] = {1, 3, 512, 512};
    size_t input_byte_len = (size_t)(1 * 3 * 512 * 512) * sizeof(float);

    OrtValue* input_tensor = NULL;
    if (check_ort_status(
            api,
            api->CreateTensorWithDataAsOrtValue(
                runner->memory_info,
                (void*)input_nchw,
                input_byte_len,
                input_shape,
                4,
                ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
                &input_tensor
            ),
            err_buf,
            err_buf_len) != 0) {
        return -1;
    }

    const char* input_names[1] = {runner->input_name};
    const OrtValue* input_values[1] = {input_tensor};
    const char* output_names[1] = {runner->target_output_name};
    OrtValue* output_tensor = NULL;

    OrtStatus* run_status = api->Run(
        runner->session,
        NULL,
        input_names,
        input_values,
        1,
        output_names,
        1,
        &output_tensor
    );

    api->ReleaseValue(input_tensor);

    if (check_ort_status(api, run_status, err_buf, err_buf_len) != 0) {
        if (output_tensor) api->ReleaseValue(output_tensor);
        return -1;
    }

    float* tensor_data = NULL;
    if (check_ort_status(api, api->GetTensorMutableData(output_tensor, (void**)&tensor_data), err_buf, err_buf_len) != 0 || !tensor_data) {
        api->ReleaseValue(output_tensor);
        return -1;
    }

    size_t copy_count = runner->num_classes < out_logits_capacity ? runner->num_classes : out_logits_capacity;
    memcpy(out_logits, tensor_data, copy_count * sizeof(float));
    api->ReleaseValue(output_tensor);
    return 0;
}

AuraOrtRunner* aura_ort_create_named_runner(
    const char* dylib_path,
    const char* model_path,
    const char* preferred_output_name,
    int intra_op_threads,
    char* err_buf,
    size_t err_buf_len
) {
    if (!dylib_path || !model_path) {
        write_err(err_buf, err_buf_len, "Invalid dylib_path or model_path");
        return NULL;
    }

    void* handle = dlopen(dylib_path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        const char* dl_err = dlerror();
        write_err(err_buf, err_buf_len, dl_err ? dl_err : "dlopen failed for libonnxruntime");
        return NULL;
    }

    typedef const OrtApiBase* (*OrtGetApiBaseFn)(void);
    OrtGetApiBaseFn get_api_base = (OrtGetApiBaseFn)dlsym(handle, "OrtGetApiBase");
    if (!get_api_base) {
        write_err(err_buf, err_buf_len, "Symbol OrtGetApiBase not found in dylib");
        dlclose(handle);
        return NULL;
    }

    const OrtApiBase* api_base = get_api_base();
    const OrtApi* api = api_base ? api_base->GetApi(17) : NULL;
    if (!api && api_base) {
        api = api_base->GetApi(ORT_API_VERSION);
    }
    if (!api) {
        write_err(err_buf, err_buf_len, "Incompatible ONNX Runtime API version");
        dlclose(handle);
        return NULL;
    }

    AuraOrtRunner* runner = (AuraOrtRunner*)calloc(1, sizeof(AuraOrtRunner));
    if (!runner) {
        write_err(err_buf, err_buf_len, "Out of memory allocating runner");
        dlclose(handle);
        return NULL;
    }
    runner->dylib_handle = handle;
    runner->api = api;

    if (check_ort_status(api, api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "AuraWallVision", &runner->env), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    if (check_ort_status(api, api->CreateSessionOptions(&runner->session_opts), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    (void)api->SetSessionGraphOptimizationLevel(runner->session_opts, ORT_ENABLE_ALL);
    if (intra_op_threads > 0) {
        OrtStatus* st = api->SetIntraOpNumThreads(runner->session_opts, intra_op_threads);
        if (st) api->ReleaseStatus(st);
    }

    if (check_ort_status(api, api->CreateSession(runner->env, model_path, runner->session_opts, &runner->session), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    if (check_ort_status(api, api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &runner->memory_info), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    OrtAllocator* allocator = NULL;
    if (check_ort_status(api, api->GetAllocatorWithDefaultOptions(&allocator), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    char* in_name_ort = NULL;
    if (check_ort_status(api, api->SessionGetInputName(runner->session, 0, allocator, &in_name_ort), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }
    runner->input_name = strdup(in_name_ort);
    (void)api->AllocatorFree(allocator, in_name_ort);

    size_t out_count = 0;
    if (check_ort_status(api, api->SessionGetOutputCount(runner->session, &out_count), err_buf, err_buf_len) != 0 || out_count == 0) {
        write_err(err_buf, err_buf_len, "Model has no outputs");
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    size_t target_out_idx = 0;
    if (preferred_output_name && preferred_output_name[0] != '\0') {
        for (size_t i = 0; i < out_count; i++) {
            char* candidate_name = NULL;
            if (api->SessionGetOutputName(runner->session, i, allocator, &candidate_name) == NULL && candidate_name != NULL) {
                int matched = (strcmp(candidate_name, preferred_output_name) == 0);
                (void)api->AllocatorFree(allocator, candidate_name);
                if (matched) {
                    target_out_idx = i;
                    break;
                }
            }
        }
    }

    char* out_name_ort = NULL;
    if (check_ort_status(api, api->SessionGetOutputName(runner->session, target_out_idx, allocator, &out_name_ort), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }
    runner->target_output_name = strdup(out_name_ort);
    (void)api->AllocatorFree(allocator, out_name_ort);

    runner->num_classes = 1;
    OrtTypeInfo* type_info = NULL;
    if (api->SessionGetOutputTypeInfo(runner->session, target_out_idx, &type_info) == NULL && type_info != NULL) {
        const OrtTensorTypeAndShapeInfo* shape_info = NULL;
        if (api->CastTypeInfoToTensorInfo(type_info, &shape_info) == NULL && shape_info != NULL) {
            size_t dim_count = 0;
            if (api->GetDimensionsCount(shape_info, &dim_count) == NULL && dim_count >= 1 && dim_count <= 4) {
                int64_t dims[4] = {0};
                if (api->GetDimensions(shape_info, dims, dim_count) == NULL) {
                    int64_t last_dim = dims[dim_count - 1];
                    if (last_dim > 0) {
                        runner->num_classes = (size_t)last_dim;
                    }
                }
            }
        }
        api->ReleaseTypeInfo(type_info);
    }

    return runner;
}

int aura_ort_run_square_nchw(
    AuraOrtRunner* runner,
    int32_t input_dim,
    const float* input_nchw,
    float* out_values,
    size_t out_capacity,
    char* err_buf,
    size_t err_buf_len
) {
    if (!runner || !runner->api || !runner->session || input_dim <= 0 || !input_nchw || !out_values || out_capacity == 0) {
        write_err(err_buf, err_buf_len, "Invalid runner, input_dim, or buffers");
        return -1;
    }

    const OrtApi* api = runner->api;
    int64_t dim64 = (int64_t)input_dim;
    int64_t input_shape[4] = {1, 3, dim64, dim64};
    size_t input_byte_len = (size_t)(3 * dim64 * dim64) * sizeof(float);

    OrtValue* input_tensor = NULL;
    if (check_ort_status(
            api,
            api->CreateTensorWithDataAsOrtValue(
                runner->memory_info,
                (void*)input_nchw,
                input_byte_len,
                input_shape,
                4,
                ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
                &input_tensor
            ),
            err_buf,
            err_buf_len) != 0) {
        return -1;
    }

    const char* input_names[1] = {runner->input_name};
    const OrtValue* input_values[1] = {input_tensor};
    const char* output_names[1] = {runner->target_output_name};
    OrtValue* output_tensor = NULL;

    OrtStatus* run_status = api->Run(
        runner->session,
        NULL,
        input_names,
        input_values,
        1,
        output_names,
        1,
        &output_tensor
    );

    api->ReleaseValue(input_tensor);

    if (check_ort_status(api, run_status, err_buf, err_buf_len) != 0) {
        if (output_tensor) api->ReleaseValue(output_tensor);
        return -1;
    }

    float* tensor_data = NULL;
    if (check_ort_status(api, api->GetTensorMutableData(output_tensor, (void**)&tensor_data), err_buf, err_buf_len) != 0 || !tensor_data) {
        api->ReleaseValue(output_tensor);
        return -1;
    }

    size_t actual_elems = runner->num_classes;
    OrtTensorTypeAndShapeInfo* out_info = NULL;
    if (api->GetTensorTypeAndShape(output_tensor, &out_info) == NULL && out_info != NULL) {
        size_t elem_cnt = 0;
        if (api->GetTensorShapeElementCount(out_info, &elem_cnt) == NULL && elem_cnt > 0) {
            actual_elems = elem_cnt;
        }
        api->ReleaseTensorTypeAndShapeInfo(out_info);
    }

    size_t copy_count = actual_elems < out_capacity ? actual_elems : out_capacity;
    memcpy(out_values, tensor_data, copy_count * sizeof(float));
    api->ReleaseValue(output_tensor);
    return 0;
}

AuraOrtRunner* aura_ort_create_dual_runner(
    const char* dylib_path,
    const char* model_path,
    const char* output_name_0,
    const char* output_name_1,
    int intra_op_threads,
    char* err_buf,
    size_t err_buf_len
) {
    if (!output_name_0 || !output_name_1) {
        write_err(err_buf, err_buf_len, "Invalid output names for dual runner");
        return NULL;
    }

    AuraOrtRunner* runner = aura_ort_create_named_runner(
        dylib_path,
        model_path,
        output_name_0,
        intra_op_threads,
        err_buf,
        err_buf_len
    );
    if (!runner) return NULL;

    const OrtApi* api = runner->api;
    OrtAllocator* allocator = NULL;
    if (check_ort_status(api, api->GetAllocatorWithDefaultOptions(&allocator), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    size_t out_count = 0;
    if (check_ort_status(api, api->SessionGetOutputCount(runner->session, &out_count), err_buf, err_buf_len) != 0 || out_count < 2) {
        write_err(err_buf, err_buf_len, "Model does not expose two outputs");
        aura_ort_destroy_runner(runner);
        return NULL;
    }

    size_t sec_idx = (out_count > 1) ? 1 : 0;
    for (size_t i = 0; i < out_count; i++) {
        char* candidate_name = NULL;
        if (api->SessionGetOutputName(runner->session, i, allocator, &candidate_name) == NULL && candidate_name != NULL) {
            int matched = (strcmp(candidate_name, output_name_1) == 0);
            (void)api->AllocatorFree(allocator, candidate_name);
            if (matched) {
                sec_idx = i;
                break;
            }
        }
    }

    char* sec_name_ort = NULL;
    if (check_ort_status(api, api->SessionGetOutputName(runner->session, sec_idx, allocator, &sec_name_ort), err_buf, err_buf_len) != 0) {
        aura_ort_destroy_runner(runner);
        return NULL;
    }
    runner->secondary_output_name = strdup(sec_name_ort);
    (void)api->AllocatorFree(allocator, sec_name_ort);

    runner->secondary_num_classes = 1;
    OrtTypeInfo* type_info = NULL;
    if (api->SessionGetOutputTypeInfo(runner->session, sec_idx, &type_info) == NULL && type_info != NULL) {
        const OrtTensorTypeAndShapeInfo* shape_info = NULL;
        if (api->CastTypeInfoToTensorInfo(type_info, &shape_info) == NULL && shape_info != NULL) {
            size_t dim_count = 0;
            if (api->GetDimensionsCount(shape_info, &dim_count) == NULL && dim_count >= 1 && dim_count <= 4) {
                int64_t dims[4] = {0};
                if (api->GetDimensions(shape_info, dims, dim_count) == NULL) {
                    int64_t last_dim = dims[dim_count - 1];
                    if (last_dim > 0) {
                        runner->secondary_num_classes = (size_t)last_dim;
                    }
                }
            }
        }
        api->ReleaseTypeInfo(type_info);
    }

    return runner;
}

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
) {
    if (!runner || !runner->api || !runner->session || !runner->secondary_output_name ||
        input_dim <= 0 || !input_nchw || !out_0 || out_0_capacity == 0 || !out_1 || out_1_capacity == 0) {
        write_err(err_buf, err_buf_len, "Invalid dual runner, input_dim, or output buffers");
        return -1;
    }

    const OrtApi* api = runner->api;
    int64_t dim64 = (int64_t)input_dim;
    int64_t input_shape[4] = {1, 3, dim64, dim64};
    size_t input_byte_len = (size_t)(3 * dim64 * dim64) * sizeof(float);

    OrtValue* input_tensor = NULL;
    if (check_ort_status(
            api,
            api->CreateTensorWithDataAsOrtValue(
                runner->memory_info,
                (void*)input_nchw,
                input_byte_len,
                input_shape,
                4,
                ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
                &input_tensor
            ),
            err_buf,
            err_buf_len) != 0) {
        return -1;
    }

    const char* input_names[1] = {runner->input_name};
    const OrtValue* input_values[1] = {input_tensor};
    const char* output_names[2] = {runner->target_output_name, runner->secondary_output_name};
    OrtValue* output_tensors[2] = {NULL, NULL};

    OrtStatus* run_status = api->Run(
        runner->session,
        NULL,
        input_names,
        input_values,
        1,
        output_names,
        2,
        output_tensors
    );

    api->ReleaseValue(input_tensor);

    if (check_ort_status(api, run_status, err_buf, err_buf_len) != 0) {
        if (output_tensors[0]) api->ReleaseValue(output_tensors[0]);
        if (output_tensors[1]) api->ReleaseValue(output_tensors[1]);
        return -1;
    }

    float* data_0 = NULL;
    float* data_1 = NULL;
    if (check_ort_status(api, api->GetTensorMutableData(output_tensors[0], (void**)&data_0), err_buf, err_buf_len) != 0 || !data_0 ||
        check_ort_status(api, api->GetTensorMutableData(output_tensors[1], (void**)&data_1), err_buf, err_buf_len) != 0 || !data_1) {
        if (output_tensors[0]) api->ReleaseValue(output_tensors[0]);
        if (output_tensors[1]) api->ReleaseValue(output_tensors[1]);
        return -1;
    }

    size_t elems_0 = runner->num_classes;
    OrtTensorTypeAndShapeInfo* info_0 = NULL;
    if (api->GetTensorTypeAndShape(output_tensors[0], &info_0) == NULL && info_0 != NULL) {
        size_t cnt = 0;
        if (api->GetTensorShapeElementCount(info_0, &cnt) == NULL && cnt > 0) elems_0 = cnt;
        api->ReleaseTensorTypeAndShapeInfo(info_0);
    }

    size_t elems_1 = runner->secondary_num_classes;
    OrtTensorTypeAndShapeInfo* info_1 = NULL;
    if (api->GetTensorTypeAndShape(output_tensors[1], &info_1) == NULL && info_1 != NULL) {
        size_t cnt = 0;
        if (api->GetTensorShapeElementCount(info_1, &cnt) == NULL && cnt > 0) elems_1 = cnt;
        api->ReleaseTensorTypeAndShapeInfo(info_1);
    }

    size_t copy_0 = elems_0 < out_0_capacity ? elems_0 : out_0_capacity;
    size_t copy_1 = elems_1 < out_1_capacity ? elems_1 : out_1_capacity;
    memcpy(out_0, data_0, copy_0 * sizeof(float));
    memcpy(out_1, data_1, copy_1 * sizeof(float));

    api->ReleaseValue(output_tensors[0]);
    api->ReleaseValue(output_tensors[1]);
    return 0;
}

void aura_ort_destroy_runner(AuraOrtRunner* runner) {
    if (!runner) return;
    const OrtApi* api = runner->api;
    if (api) {
        if (runner->session) api->ReleaseSession(runner->session);
        if (runner->session_opts) api->ReleaseSessionOptions(runner->session_opts);
        if (runner->memory_info) api->ReleaseMemoryInfo(runner->memory_info);
        if (runner->env) api->ReleaseEnv(runner->env);
    }
    if (runner->input_name) free(runner->input_name);
    if (runner->target_output_name) free(runner->target_output_name);
    if (runner->secondary_output_name) free(runner->secondary_output_name);
    if (runner->dylib_handle) dlclose(runner->dylib_handle);
    free(runner);
}
