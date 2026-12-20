#include <node_api.h>
#include <stdlib.h>

extern char *orca_dispatch(const char *request);
extern void orca_release(char *reply);

static napi_value dispatch(napi_env env, napi_callback_info info) {
  napi_value arg, response;
  size_t count = 1, size;
  if (napi_get_cb_info(env, info, &count, &arg, NULL, NULL) != napi_ok ||
      count != 1 || napi_get_value_string_utf8(env, arg, NULL, 0, &size) != napi_ok ||
      size > 1024 * 1024) {
    napi_throw_type_error(env, NULL, "Expected a bounded JSON request");
    return NULL;
  }
  char *request = malloc(size + 1);
  if (!request || napi_get_value_string_utf8(env, arg, request, size + 1, NULL) != napi_ok) {
    free(request);
    napi_throw_error(env, NULL, "Cannot decode request");
    return NULL;
  }
  char *reply = orca_dispatch(request);
  free(request);
  napi_status status = napi_create_string_utf8(env, reply, NAPI_AUTO_LENGTH, &response);
  orca_release(reply);
  if (status != napi_ok) {
    napi_throw_error(env, NULL, "Cannot encode result");
    return NULL;
  }
  return response;
}

NAPI_MODULE_INIT() {
  napi_value fn;
  if (napi_create_function(env, "dispatch", NAPI_AUTO_LENGTH, dispatch, NULL, &fn) != napi_ok)
    return NULL;
  return fn;
}
